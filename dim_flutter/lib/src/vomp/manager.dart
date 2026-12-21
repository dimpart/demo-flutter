/* license: https://mit-license.org
 *
 *  Magpie Bridge
 *
 *                               Written in 2026 by Moky <albert.moky@gmail.com>
 *
 * ==============================================================================
 * The MIT License (MIT)
 *
 * Copyright (c) 2026 Albert Moky
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 * ==============================================================================
 */
import 'dart:io';
import 'dart:math' show min;

import 'package:dim_client/common.dart' show ID;
import 'package:lnc/log.dart';
import 'package:magpipe/magpipe.dart';

import '../utils/host.dart';
import 'pipeline.dart';
import 'speedometer.dart';

/// Pipe manager: owns the peer registry (did -> pipelines), resolves
/// inbound packets back to their owning did(s), re-issues bridge
/// permits and revives dead direct links. Measuring and picking the
/// pipes is delegated to the [PipeSpeedometer] (speedometer.dart,
/// vomp/rtt.md): this class hands it each registered peer and asks it
/// back for the fastest pipe.
///
/// Embedded in MagpieClient and driven by its keepAlive() - the tick
/// runs BEFORE hub.keepAlive, so the probe PING refreshes the pipe's
/// last-send time and the hub adds no duplicate heartbeat.
class PipeManager with PayloadMixIn, Logging {
  PipeManager({required MagHub hub, this.onPipelinesReady})
      : _hub = hub, _speedo = PipeSpeedometer(hub: hub);

  // tunings (vomp/client.md section 7)
  /// Revival gates in seconds between consecutive re-dials of a
  /// not-ready link (Fibonacci x 7): denser early, and the last gate
  /// repeats forever - a not-ready link keeps retrying for as long as
  /// it stays registered (a live call), never abandoned mid-call.
  static const List<int> reprobeGates = [7, 7, 14, 21, 35, 56, 91];

  /// cap of the bridge entries per peer (fake-bridge resource attack);
  /// when a new entry overflows it, the worst-ranked one is dropped
  static const int maxBridgesPerPeer = 8;

  /// cap of the direct endpoints per peer, same policy as the bridges
  static const int maxSocketsPerPeer = 8;

  /// min interval between two send-failure fallback rounds per receiver
  static const int fallbackInterval = 10; // seconds

  /// A bridge link silent longer than this at app foreground resume is
  /// likely dead (the NAT mapping expired while backgrounded) -
  /// [resumeBridges] re-dials it instead of waiting for the 60s
  /// session-stale detection.
  ///
  /// MUST stay well above the link heartbeat interval (Config
  /// 'heartbeat_interval', 10s): a healthy idle link sees a downlink
  /// only once per heartbeat round, so a 5s threshold read healthy
  /// links as dead - every signaling-time resume() then tore the whole
  /// data plane down (close + rebind) mid-call-setup, and the accept
  /// signaling went out with empty port info (the handshakes were still
  /// on their way back) - the caller was left without candidates.
  static const int resumeStaleAfter = 35; // seconds

  /// One heartbeat round (MUST match Config 'heartbeat_interval', 10s):
  /// a link silent longer than this at app foreground resume has missed
  /// a full heartbeat - it gets probed and verified (see MagpieClient
  /// resume()).
  static const int heartbeatStaleAfter = 10; // seconds

  /// How long the foreground resume waits for the heartbeat replies
  /// before declaring the shared socket dead and rebinding it.
  static const Duration verifyDelay = Duration(seconds: 3);

  /// consecutive "connection unconfirmed" FAILs before the bridge link
  /// is re-handshaken (docs/client.md section 4.3)
  static const int maxUnconfirmedFails = 3;

  /// min interval between two FAIL-triggered re-handshakes per bridge
  /// endpoint (the unsigned FAIL is forgeable - a flood must not drive
  /// the re-handshake loop)
  static const int reconnectInterval = 30; // seconds

  /// min interval between two "ACK!" re-sends per bridge endpoint
  static const int ackResendInterval = 1; // seconds

  /// Fired when the first probe PONG of a peer arrives after none was
  /// ready: the data-plane 'connected' transition.
  void Function(ID did)? onPipelinesReady;

  final MagHub _hub;
  final PipeSpeedometer _speedo;

  /// did -> pipelines
  final Map<ID, PeerPipelines> _peers = {};

  /// peers with at least one ready pipe (last known state)
  final Set<ID> _connected = {};

  /// reverse indexes: link endpoint -> owner did(s)
  final Map<SocketAddress, Set<ID>> _directOwners = {};
  final Map<SocketAddress, Set<ID>> _bridgeOwners = {};

  /// every bridge endpoint I dialed (my own registrations included)
  final Map<SocketAddress, _BridgeState> _bridgeStates = {};

  /// direct link reviving: the last dial time and the consecutive
  /// failed revival round (index into reprobeGates)
  final Map<SocketAddress, DateTime?> _lastProbe = {};
  final Map<SocketAddress, int> _reprobeRounds = {};

  /// bridge link reviving: the last revival time and the consecutive
  /// failed revival round (index into reprobeGates)
  final Map<SocketAddress, DateTime> _lastBridgeRevive = {};
  final Map<SocketAddress, int> _bridgeReviveRounds = {};

  /// my last "ACK!" per bridge endpoint: the registration proof kept
  /// for the idempotent re-send (docs/client.md section 4.3)
  final Map<SocketAddress, Magpie> _lastAcks = {};

  /// consecutive "connection unconfirmed" FAILs per bridge endpoint,
  /// with the rate-limit stamps for the re-sends and re-handshakes
  final Map<SocketAddress, int> _ackFails = {};
  final Map<SocketAddress, DateTime> _lastAckResend = {};
  final Map<SocketAddress, DateTime> _lastReconnect = {};

  /// last send-failure fallback round per receiver
  final Map<ID, DateTime> _fallbacks = {};

  /// Snapshot every registered peer's pipelines (endpoints + bids):
  /// taken before a socket rebind, restored after - the peers' own
  /// registrations survive my rebind, only mine die.
  Map<ID, PeerPipelines> snapshotPipelines() => Map.of(_peers);

  /// Re-register the peers' pipelines after a socket rebind: without
  /// this the call goes deaf/mute - my probes/media cannot leave (no
  /// pipelines to send on), and the peer's snapshot did not change, so
  /// no 'update' signaling will come to re-register them.
  void restorePipelines(Map<ID, PeerPipelines> snapshot) {
    if (snapshot.isNotEmpty) {
      final peers = snapshot.keys.map((did) => did.toString()).join(', ');
      logWarning('[magpie] restoring pipelines: $peers');
    }
    for (var peer in snapshot.values) {
      updatePipelines(peer.did, peer.bridges.values, peer.sockets.values);
    }
  }

  /// Register the peer's port info (from its 'dial'/'accept' signaling):
  /// dial every bridge server and every direct endpoint listed there.
  /// Both lists are deduped by endpoint; existing links are reused.
  void updatePipelines(ID did, Iterable<BridgeEntry> bridges, Iterable<SocketEntry> sockets) {
    var peer = _peers[did];
    if (peer == null) {
      peer = PeerPipelines(did);
      _peers[did] = peer;
    }
    for (var entry in bridges) {
      // a changed bid at the same endpoint (peer re-handshaked) leaves
      // the old sample key stale: drop it, or it leaks forever
      final old = peer.bridges[entry.endpoint];
      if (old != null && old.bid != entry.bid) {
        _speedo.dropBridge(entry.endpoint, old.bid);
      }
      if (peer.mergeBridge(entry)) {
        _owners(_bridgeOwners, entry.endpoint).add(did);
        _connectBridge(entry.endpoint);
      }
      // fresh signaling re-arms the revival schedule: the peer just
      // proved this bridge is still in use
      _bridgeReviveRounds[entry.endpoint] = 0;
    }
    for (var entry in sockets) {
      if (peer.mergeSocket(entry)) {
        _owners(_directOwners, entry.endpoint).add(did);
        _connectDirect(entry.endpoint);
      }
      // fresh signaling re-arms the revival schedule: the peer just
      // proved this endpoint is still in use
      _reprobeRounds[entry.endpoint] = 0;
    }
  }

  /// Cap the peer's bridge entries at [maxBridgesPerPeer] (client.md
  /// section 7 - fake-bridge resource attack). Runs in the tick, NOT at
  /// registration time: eviction waits for evidence - a bridge is
  /// dropped only when provably dead (handshake failed or budget
  /// exhausted) or the slowest among the measured, so fresh entries
  /// always get their chance to be measured. The shared link stays:
  /// other peers may live on the same bridge server.
  void _trimBridges(PeerPipelines peer, DateTime now) {
    while (peer.bridges.length > maxBridgesPerPeer) {
      final worst = _speedo.worstBridge(peer, now);
      if (worst == null) {
        break; // everything left is still in its grace period
      }
      final bid = peer.bridges[worst]!.bid;
      peer.bridges.remove(worst);
      _speedo.dropBridge(worst, bid);
    }
  }

  /// Cap the peer's direct endpoints at [maxSocketsPerPeer], same
  /// evidence-based eviction as [_trimBridges]. The reverse index is
  /// cleaned along (resolve and the revive loop scan it directly), and
  /// an endpoint left with no owner gets its link disconnected, so an
  /// evicted endpoint leaves the revive loop for good.
  void _trimSockets(ID did, PeerPipelines peer, DateTime now) {
    while (peer.sockets.length > maxSocketsPerPeer) {
      final worst = _speedo.worstSocket(peer, now);
      if (worst == null) {
        break; // everything left is still in its grace period
      }
      peer.sockets.remove(worst);
      final owners = _directOwners[worst];
      if (owners != null) {
        owners.remove(did);
        if (owners.isNotEmpty) {
          continue; // another did still lives on this endpoint
        }
        _directOwners.remove(worst);
      }
      _reprobeRounds.remove(worst);
      _lastProbe.remove(worst);
      _hub.disconnect(worst); // orphaned: free the link
      _speedo.dropDirect(worst);
    }
  }

  /// Register on my own bridge servers: dial each of them (B=1) so that
  /// myBridges / mySockets carry my port info for the first dial.
  /// Idempotent per endpoint.
  void connectBridges(Iterable<SocketAddress> servers) {
    for (var remote in servers) {
      _bridgeStates.putIfAbsent(remote, _BridgeState.new);
      _hub.connectBridge(remote);
    }
  }

  /// The app-layer watchdog saw the media path go silent (a call entering
  /// its 'reconnecting' state): a bridge session may still look 'ready'
  /// while its NAT mapping or server record is already gone - a network
  /// switch keeps the local socket alive, only the source address the
  /// server observes changes, so nothing within this layer notices before
  /// the record times out (record_active_timeout). Re-dial every bridge
  /// right away: the fresh handshake yields a fresh bid, which the upper
  /// layer pushes to the peer as its new port info.
  ///
  /// The revival pacing is restarted here, as if the first re-dial had
  /// just gone out - the regular ladder ([reprobeGates]) owns the rounds
  /// after it. Call this on an edge, NOT on every tick: it would keep
  /// pushing the next revival round away.
  void suspectBridges() {
    final now = DateTime.now();
    for (var remote in _bridgeStates.keys) {
      _lastBridgeRevive[remote] = now;
      _bridgeReviveRounds[remote] = 1;
      final link = _hub.getBridgeLink(remote);
      if (link == null) {
        logWarning('[magpie] suspect: bridge $remote has no link, dialing');
        _connectBridge(remote); // dropped earlier: dial a fresh link
        continue;
      }
      if (!link.ready) {
        // already re-handshaking: its own budget (5 SYNs, 1s apart) plays
        // out, the ladder above picks it up afterwards
        logInfo('[magpie] suspect: bridge $remote still handshaking, keep its budget');
        continue;
      }
      // the session looks alive, the path does not: drop it and dial fresh
      logWarning('[magpie] suspect: bridge $remote ready but silent, redialing');
      _hub.disconnect(remote);
      _connectBridge(remote);
    }
  }

  /// App foreground resume: the NAT mappings may have expired and the
  /// server records aged out while backgrounded - the media path is
  /// unknown until a fresh packet proves it alive. Re-dial every bridge
  /// that has been silent (fresh links, fresh budget, permits
  /// re-asserted on the completion edge) instead of gambling that the
  /// old sessions are still valid.
  void resumeBridges() {
    final now = DateTime.now();
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      if (link == null) {
        _connectBridge(remote); // dropped earlier: dial a fresh link
        continue;
      }
      // alive: ready AND a downlink packet arrived within the threshold
      final last = link.lastTimeReceived;
      final alive = link.ready &&
          last != null &&
          now.difference(last).inSeconds < resumeStaleAfter;
      if (alive) {
        continue;
      }
      logInfo('[magpie] resume: re-dialing bridge: $remote');
      _hub.disconnect(remote); // drop the possibly-dead link
      _connectBridge(remote);  // fresh link: fresh budget, permits edge
    }
  }

  /// Drop every registration (the shared socket stays owned by the hub).
  void close() {
    _peers.clear();
    _directOwners.clear();
    _bridgeOwners.clear();
    _bridgeStates.clear();
    _reprobeRounds.clear();
    _lastProbe.clear();
    _bridgeReviveRounds.clear();
    _lastBridgeRevive.clear();
    _fallbacks.clear();
    _connected.clear();
  }

  /// Tear down everything registered for [did] (on hangup): direct
  /// endpoints with no other owner get their links disconnected, bridge
  /// pipes are removed by the peer's bid ('DENY' + local pipe drop) -
  /// the bridge links themselves stay, they are shared (my own
  /// registrations and other peers may live on the same server).
  void removePipelines(ID did) {
    final peer = _peers.remove(did);
    if (peer == null) {
      return;
    }
    for (var remote in peer.sockets.keys) {
      final owners = _directOwners[remote];
      if (owners != null) {
        owners.remove(did);
        if (owners.isNotEmpty) {
          continue; // another did still lives on this endpoint
        }
        _directOwners.remove(remote);
      }
      _reprobeRounds.remove(remote);
      _lastProbe.remove(remote);
      _hub.disconnect(remote);
      _speedo.dropDirect(remote);
    }
    for (var entry in peer.bridges.entries) {
      final remote = entry.key;
      final owners = _bridgeOwners[remote];
      if (owners != null) {
        owners.remove(did);
        if (owners.isNotEmpty) {
          continue; // another did still lives on this endpoint
        }
        _bridgeOwners.remove(remote);
      }
      final bid = entry.value.bid;
      final link = _hub.getBridgeLink(remote);
      if (link != null) {
        // last peer on this bridge: the expected state is 'no permits
        // at all', so wipe the whole table ('DENY *') - this also
        // removes residue from earlier calls whose DENY was lost on
        // the wire (the local pipes are dropped along)
        link.deny(const [1, 2, 3]);
        final state = _bridgeStates[remote];
        if (state != null) {
          state.accepted = null;
        }
      }
      _speedo.dropBridge(remote, bid);
    }
    _fallbacks.remove(did);
    _connected.remove(did);
  }

  /// My own registration on every ready bridge: entries of my
  /// 'magpie-bridges' list for dial/accept signaling.
  List<BridgeEntry> get myBridges {
    final list = <BridgeEntry>[];
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      if (link == null || !link.ready || link.bid == 0) {
        continue;
      }
      list.add(BridgeEntry(host: remote.host, port: remote.port, bid: link.bid));
    }
    return list;
  }

  /// How many bridge endpoints are configured (ready or not): zero means
  /// the app has no bridges at all, a non-zero count with empty [myBridges]
  /// means the handshakes are on their way back (e.g. after background).
  int get bridgeEndpointCount => _bridgeStates.length;

  /// Snapshot of my own bridge endpoints with their live link states
  /// (one entry per configured server, ready or still handshaking) -
  /// the waiting UI renders this so the user sees the bridge readiness
  /// while dialing/ringing, independent of any call. No rtt here: the
  /// speedometer probes peer paths only, not my own registrations.
  List<PipeStatus> myBridgeStatus() {
    final list = <PipeStatus>[];
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      final ready = link != null && link.ready && link.bid != 0;
      list.add(PipeStatus(bridge: true, remote: remote, ready: ready));
    }
    return list;
  }

  /// Snapshot of the peer's candidate paths with their live link states
  /// (one entry per registered bridge/direct endpoint) - the connecting
  /// UI renders this so the user sees which lines are being tried.
  List<PipeStatus> status(ID did) {
    final peer = _peers[did];
    if (peer == null) {
      return const [];
    }
    final list = <PipeStatus>[];
    for (var entry in peer.bridges.entries) {
      final link = _hub.getBridgeLink(entry.key);
      final ready = link != null && link.ready;
      list.add(PipeStatus(
        bridge: true,
        remote: entry.key,
        ready: ready,
        rtt: ready
            ? _speedo.rttOf(bridge: true, remote: entry.key, bid: entry.value.bid)
            : null,
      ));
    }
    for (var remote in peer.sockets.keys) {
      final link = _hub.getDirectLink(remote);
      final ready = link != null && link.ready;
      list.add(PipeStatus(
        bridge: false,
        remote: remote,
        ready: ready,
        rtt: ready ? _speedo.rttOf(bridge: false, remote: remote, bid: 0) : null,
      ));
    }
    return list;
  }

  /// The NAT mappings my bridges observed: entries of my 'magpie-sockets'
  /// list for dial/accept signaling (deduped, all-cone NAT shares one).
  /// Only committed sessions count (bid != 0): after a reconnect the
  /// link keeps the previous session's 'observedAddress' until the new
  /// SYN_ACK arrives - advertising that stale mapping as a direct
  /// candidate only produces a path that can never answer the probes.
  List<SocketEntry> get mySockets {
    final seen = <String>{};
    final list = <SocketEntry>[];
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      if (link == null || link.bid == 0) {
        continue;
      }
      final observed = link.observedAddress;
      if (observed == null) {
        continue;
      }
      final addr = _parseObserved(observed);
      if (addr == null) {
        continue;
      }
      if (!seen.add('${addr.$1.address}:${addr.$2}')) {
        continue;
      }
      list.add(SocketEntry(host: addr.$1, port: addr.$2));
    }
    return list;
  }

  /// The fastest ready pipe to the receiver, ranked by the speedometer
  /// (direct first, then by measured rtt). Returns null when the peer
  /// is not registered or no pipe is ready - in the latter case a
  /// rate-limited fallback round re-dials the peer's endpoints
  /// (client.md section 4).
  MagPipe? fastestPipe(ID receiver) {
    final peer = _peers[receiver];
    if (peer == null) {
      return null;
    }
    final pipe = _speedo.fastestPipe(peer);
    if (pipe == null) {
      _connected.remove(receiver); // back to 'connecting' state
      _fallback(receiver, peer);
    }
    return pipe;
  }

  /// The fastest pipe of the peer without the fallback side effect:
  /// for read-only polling (the UI status display) - letting the data
  /// plane's own path selection drive the fallback rounds, not the
  /// view refreshes.
  MagPipe? peekFastestPipe(ID receiver) {
    final peer = _peers[receiver];
    if (peer == null) {
      return null;
    }
    return _speedo.fastestPipe(peer);
  }

  /// Send-failure fallback: the receiver has registered endpoints yet
  /// no ready pipe - re-kick the dialing of every endpoint (missing
  /// links get dialed, stuck ones dropped and re-dialed), so the next
  /// ticks find a path. Rate limited to one round per receiver per
  /// [fallbackInterval].
  void _fallback(ID receiver, PeerPipelines peer) {
    final now = DateTime.now();
    final last = _fallbacks[receiver];
    if (last != null && now.difference(last).inSeconds < fallbackInterval) {
      return;
    }
    _fallbacks[receiver] = now;
    for (var remote in peer.bridges.keys) {
      if (_hub.getBridgeLink(remote) == null) {
        _connectBridge(remote);
      }
    }
    for (var remote in peer.sockets.keys) {
      final link = _hub.getDirectLink(remote);
      if (link == null) {
        _connectDirect(remote);
      } else if (link.closed || link.needsReconnect(now)) {
        _redial(now, remote);
      }
    }
  }

  /// Resolve the owning did(s) of a received packet: direct links match
  /// by the peer endpoint; bridge links also require the packet's source
  /// bid to be the one the peer announced (vomp/client.md section 5).
  Set<ID>? _resolveOwners(MagLink link, Packet packet) {
    final remote = link.remoteAddress;
    if (link is DirectLink) {
      return _directOwners[remote];
    }
    // bridge link (B=1): the packet's source bid must be the one the
    // peer announced in its 'magpie-bridges' entry on this bridge
    final owners = _bridgeOwners[remote];
    if (owners == null || owners.isEmpty) {
      return null;
    }
    for (var did in owners) {
      final entry = _peers[did]?.bridges[remote];
      if (entry != null && entry.bid == packet.source) {
        return {did};
      }
    }
    return null;
  }

  /// Feed every inbound packet here: a PONG with a valid echoed
  /// 'start_time' samples its pipe's rtt (speedometer) and marks the
  /// resolved peer(s) as connected - the first one after a 'none ready'
  /// period fires [onPipelinesReady] -; a bridge 'FAIL' penalizes the
  /// pipe it concerns (maglink.md #7: the upper layer decides). Either
  /// way the packet resolves back to its owner did(s).
  Set<ID>? onPacketReceived(Packet packet, MagLink link) {
    // any downlink packet other than the "connection unconfirmed" FAIL
    // proves the session - the re-send/re-handshake budget starts over
    if (packet.command != Command.FAIL) {
      _ackFails.remove(link.remoteAddress);
    }
    final senders = _resolveOwners(link, packet);
    if (packet.command == Command.PONG) {
      // if (link is DirectLink) {
      //   return senders; // TEST: direct stays unmeasured - it ranks bottom
      // }
      if (!_speedo.onPongReceived(packet, link)) {
        _logPong('ignored (no start_time)', link);
      } else if (senders == null || senders.isEmpty) {
        // the probe round-trip worked, but the endpoint answers no
        // registered peer - the re-handshake likely changed the bid
        _logPong('unresolved owner', link);
      } else {
        for (var did in senders) {
          if (_connected.add(did)) {
            logInfo('[magpie] pipelines ready: $did');
            onPipelinesReady?.call(did);
          }
        }
      }
    } else if (packet.command == Command.FAIL && link is BridgeLink) {
      _onFail(packet, link);
    }
    return senders;
  }

  // rate-limited PONG diagnostics: an unanswered or unresolved probe is
  // the reason a connecting call never leaves 'Connecting' - make it
  // visible (the wire counters keep moving either way). Rate limited
  // per bridge: the heartbeats fire in the same tick, so a shared
  // limiter would let the fastest bridge mask every other bridge.
  static final Map<String, DateTime> _lastPongLogs = {};

  void _logPong(String msg, MagLink link) {
    final now = DateTime.now();
    final address = link.remoteAddress;
    final key = '${address.host.address}:${address.port}';
    final last = _lastPongLogs[key];
    if (last != null && now.difference(last) < const Duration(seconds: 5)) {
      return;
    }
    _lastPongLogs[key] = now;
    logWarning('[magpie] $msg: $address');
  }

  /// Bridge 'FAIL': the signed ones with 'src-target'/'sources'
  /// (maglink.md #7) mean the server could not forward to those bids -
  /// peer offline, or a stale bid after the peer's re-handshake; sample
  /// the matching pipes at the rtt cap, so the ranking drops them until
  /// a fresh PONG proves the path again (recovery from the peer's side
  /// stays the DIMP 'update' signaling's job, client.md section 8).
  /// The unsigned 'src-command'-only one is the "connection
  /// unconfirmed" hint instead: the server holds no record for this
  /// socket - run the recovery policy ([_onUnconfirmedFail]).
  void _onFail(Magpie packet, BridgeLink link) {
    final remote = link.remoteAddress;
    final info = decodePayload(packet.payload);
    if (info['src-target'] == null && info['sources'] == null) {
      if (info['src-command'] != null) {
        _onUnconfirmedFail(link, DateTime.now());
      }
      return;
    }
    final bids = <int>{};
    final target = info['src-target'];
    if (target is int) {
      bids.add(target);
    }
    final sources = info['sources'];
    if (sources is List) {
      for (var bid in sources) {
        if (bid is int) {
          bids.add(bid);
        }
      }
    }
    for (var did in _bridgeOwners[remote] ?? const <ID>{}) {
      final entry = _peers[did]?.bridges[remote];
      if (entry != null && bids.contains(entry.bid)) {
        _speedo.penalizeBridge(remote, entry.bid);
      }
    }
  }

  /// The "connection unconfirmed" FAIL policy (docs/client.md §4.3):
  /// re-send the kept "ACK!" first - idempotent, the token may still
  /// verify and the lightweight heal keeps the bid (and with it every
  /// peer's targeting) - and re-handshake when the resends stop
  /// healing. Both actions are rate-limited: the unsigned FAIL is
  /// forgeable, a flood must not drive the loop.
  void _onUnconfirmedFail(BridgeLink link, DateTime now) {
    final remote = link.remoteAddress;
    final fails = (_ackFails[remote] ?? 0) + 1;
    _ackFails[remote] = fails;
    if (fails < maxUnconfirmedFails) {
      final lastResend = _lastAckResend[remote];
      if (lastResend != null &&
          now.difference(lastResend).inSeconds < ackResendInterval) {
        return;  // rate limited
      }
      _lastAckResend[remote] = now;
      final ack = _lastAcks[remote];
      if (ack != null) {
        // byte-identical to the original handshake wave: pre-signed
        // for the encrypted mode; plain-mode stays unsigned
        link.sendPacket(ack, encryptedMode: false);
      }
      return;
    }
    final lastReconnect = _lastReconnect[remote];
    if (lastReconnect != null &&
        now.difference(lastReconnect).inSeconds < reconnectInterval) {
      return;  // re-handshake already done recently: give it a chance
    }
    _lastReconnect[remote] = now;
    _ackFails.remove(remote);
    _lastAckResend.remove(remote);
    _lastAcks.remove(remote);
    logWarning('[magpie] unconfirmed x$fails - re-handshaking: $remote');
    if (!link.reconnect(now)) {
      // the lib's retry budget is exhausted: drop the quiet link and
      // dial a fresh one (fresh budget, permits edge)
      _hub.disconnect(remote);
      _connectBridge(remote);
    }
  }

  /// Whether every bridge link has gone silent (no downlink for
  /// [staleAfter] seconds): on app foreground resume this marks the
  /// shared UDP socket as suspect - the network may have changed while
  /// the process was frozen, and re-dialing on a dead socket never
  /// reaches the servers.
  bool allBridgesStale(int staleAfter) {
    if (_bridgeStates.isEmpty) {
      return false; // nothing registered: not the socket's fault
    }
    final now = DateTime.now();
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      final last = link?.lastTimeReceived;
      final alive = link != null && link.ready &&
          last != null && now.difference(last).inSeconds < staleAfter;
      if (alive) {
        return false;
      }
    }
    return true;
  }

  /// Keep my own "ACK!" per bridge link: the registration proof for
  /// the idempotent re-send (docs/client.md §4.3).
  void onAckSent(Magpie packet, MagLink link) {
    if (packet.command == Command.ACK && link is BridgeLink) {
      _lastAcks[link.remoteAddress] = packet;
    }
  }

  /// Most likely a peer's direct-connect 'SYN?': complete the handshake
  /// when the endpoint belongs to a registered peer, else ignore.
  void onUnknownPeer(SocketAddress remote) {
    if (_directOwners.containsKey(remote)) {
      _connectDirect(remote);
    }
  }

  //
  //   Internals
  //

  /// Called before hub.keepAlive: re-issue the bridge permits ('ACPT')
  /// whenever the handshake has (re-)completed ('reconnect' clears pipes
  /// and permits server-side, and 'accept' is a no-op while
  /// re-handshaking, so each completion must be followed up -
  /// maglink.md section 2, case #8), probe every pipe, revive dead
  /// direct links.
  void tick(DateTime now) {
    _reaccept(now);
    for (var entry in _peers.entries) {
      _speedo.probePeer(entry.value);
      _trimBridges(entry.value, now);
      _trimSockets(entry.key, entry.value, now);
    }
    _reviveDirects(now);
    _reviveBridges(now);
  }

  /// Revive bridge links on a growing gate (the same Fibonacci
  /// schedule as the directs): a fresh link bursts 5 SYNs (the
  /// handshake budget), the gate paces the next burst. Ready edges
  /// reset the schedule; the last gate repeats forever - a dead
  /// bridge is retried for as long as the app lives, at ~5 SYNs per
  /// 91s in the worst case.
  void _reviveBridges(DateTime now) {
    for (var remote in _bridgeStates.keys) {
      final link = _hub.getBridgeLink(remote);
      if (link == null) {
        _connectBridge(remote); // dropped earlier: dial a fresh link
        continue;
      }
      if (link.ready) {
        _bridgeReviveRounds.remove(remote);
        continue;
      }
      final rounds = _bridgeReviveRounds[remote] ?? 0;
      final gate = reprobeGates[min(rounds, reprobeGates.length - 1)];
      final last = _lastBridgeRevive[remote];
      if (last != null && now.difference(last).inSeconds < gate) {
        continue;
      }
      _lastBridgeRevive[remote] = now;
      _bridgeReviveRounds[remote] = rounds + 1;
      logWarning('[magpie] reviving bridge link: $remote');
      _hub.disconnect(remote); // drop the quiet link, free the budget
      _connectBridge(remote);  // ... and dial a fresh one
    }
  }

  void _reaccept(DateTime now) {
    for (var remote in _bridgeStates.keys) {
      final state = _bridgeStates[remote]!;
      final link = _hub.getBridgeLink(remote);
      if (link == null || !link.ready || link.bid == 0) {
        state.ready = false;
        continue;
      }
      if (link.needsReconnect(now)) {
        state.accepted = null; // permits died with the old session
        state.ready = false;
        continue;
      }
      if (state.bid != link.bid) {
        // fresh session: a fast handshake completes between two ticks,
        // so the needsReconnect check above misses it - the server-side
        // permits died with the old record either way, re-issue
        state.accepted = null;
        state.bid = link.bid;
      }
      // handshake completion edge: wipe my permit table server-side
      // ('DENY *', atomic clear per docs/protocol.md section 6.2) so
      // residue from a crashed call or a lost DENY cannot accumulate -
      // the current set is re-asserted right below in the same pass;
      // the peer's own grant keeps the media path alive in between
      // (forwarding matches either allowlist). Only my own record is
      // touched: permits are per-device (one record per socket), the
      // same DIMP user's other devices own separate records.
      if (!state.ready) {
        link.deny(const [1, 2, 3]);
        state.accepted = null;
      }
      state.ready = true;
      final bids = _bidsOnBridge(remote);
      final accepted = state.accepted;
      if (accepted != null && _sameBids(accepted, bids)) {
        continue;
      }
      // revoke the permits that fell out of the set (peer re-handshaked
      // into a new bid, entries trimmed): the server-side slots must be
      // freed, or an accumulating table blocks new calls
      if (accepted != null) {
        final stale = accepted.where((bid) => !bids.contains(bid)).toList();
        if (stale.isNotEmpty) {
          link.deny(stale);
        }
      }
      state.accepted = bids;
      if (bids.isEmpty) {
        continue; // nothing left to accept on this bridge
      }
      link.accept(bids.toList());
    }
  }

  /// The peer bids that must be permitted on this bridge: every did
  /// registered with a 'magpie-bridges' entry on it.
  Set<int> _bidsOnBridge(SocketAddress remote) {
    final bids = <int>{};
    for (var did in _bridgeOwners[remote] ?? const <ID>{}) {
      final entry = _peers[did]?.bridges[remote];
      if (entry != null && entry.bid != 0) {
        bids.add(entry.bid);
      }
    }
    return bids;
  }

  /// Revive dead direct links: the hub only retries the handshake within
  /// its budget, past it the link goes quiet - re-dial from scratch,
  /// rate limited (vomp/client.md section 3.4).
  void _reviveDirects(DateTime now) {
    for (var remote in _directOwners.keys) {
      final link = _hub.getDirectLink(remote);
      if (link == null) {
        _connectDirect(remote); // dropped earlier: dial a fresh link
        continue;
      }
      if (link.ready) {
        _reprobeRounds.remove(remote);
        continue;
      }
      if (link.closed || link.needsReconnect(now)) {
        _redial(now, remote);
      }
    }
  }

  /// Drop the stuck link and dial a fresh one (re-grants the handshake
  /// budget). The gate between re-dials grows per consecutive failed
  /// round (reprobeGates, Fibonacci x 7) and never gives up while the
  /// endpoint stays registered (a live call): a direct path that turns
  /// viable mid-call is caught within one gate, and the ranking
  /// switches to it on its first PONG (rtt.md section 4).
  void _redial(DateTime now, SocketAddress remote) {
    final rounds = _reprobeRounds[remote] ?? 0;
    final gate = reprobeGates[min(rounds, reprobeGates.length - 1)];
    final last = _lastProbe[remote];
    if (last != null && now.difference(last).inSeconds < gate) {
      return;
    }
    _lastProbe[remote] = now;
    _reprobeRounds[remote] = rounds + 1;
    _hub.disconnect(remote); // drop the stuck link
    _connectDirect(remote);  // ... and dial a fresh link (resets its budget)
  }

  /// Dial the bridge server (B=1) and start bookkeeping: idempotent,
  /// an already dialed endpoint is reused as-is.
  void _connectBridge(SocketAddress remote) {
    _bridgeStates.putIfAbsent(remote, _BridgeState.new);
    _lastBridgeRevive[remote] ??= DateTime.now();
    _hub.connectBridge(remote);
  }

  /// Dial the peer's direct endpoint (B=0) and start bookkeeping:
  /// idempotent, an already dialed endpoint is reused as-is.
  void _connectDirect(SocketAddress remote) {
    _lastProbe[remote] ??= DateTime.now();
    _hub.connect(remote);
  }

  static Set<ID> _owners(Map<SocketAddress, Set<ID>> owners, SocketAddress remote) =>
      owners.putIfAbsent(remote, () => {});

  static bool _sameBids(Set<int> a, Set<int> b) =>
      a.length == b.length && a.containsAll(b);

  /// 'ip:port' (or '[ipv6]:port') as carried by the 'SYN!' 'UDP' field.
  static (InternetAddress, int)? _parseObserved(String observed) {
    final i = observed.lastIndexOf(':');
    if (i < 0) {
      return null;
    }
    final port = HostUtils.parsePort(int.tryParse(observed.substring(i + 1)));
    if (port == null) {
      return null;
    }
    var host = observed.substring(0, i);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    final addr = HostUtils.parseIPv4(host);
    if (addr == null) {
      return null;
    }
    return (addr, port);
  }
}

/// Snapshot of one candidate path of a peer: the endpoint as registered
/// by the signaling, plus the live link state (the connecting UI renders
/// these so the user sees which lines are being tried).
class PipeStatus {
  PipeStatus({required this.bridge, required this.remote, required this.ready, this.rtt});

  final bool bridge;

  /// the peer's bridge server, or its direct endpoint
  final SocketAddress remote;

  /// whether the link has completed its handshake
  final bool ready;

  /// latest probe sample in milliseconds (null = not measured yet)
  final double? rtt;
}

/// Per bridge endpoint bookkeeping: the bid set permitted in the current
/// session (null = never accepted since the last handshake), the bid
/// it was issued for (a fresh session invalidates the server-side
/// permits even when the bid set is unchanged), and the last known
/// link readiness (the false -> true edge = handshake just completed).
class _BridgeState {
  Set<int>? accepted;
  int? bid;
  bool ready = false;
}
