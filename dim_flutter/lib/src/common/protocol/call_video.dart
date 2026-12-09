/* license: https://mit-license.org
 *
 *  DIM-SDK : Decentralized Instant Messaging Software Development Kit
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
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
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
import 'package:dim_client/common.dart';

import 'call.dart';

///  Video call command: {
///      "type"    : 0x86,
///      "sn"      : 12345,
///      "time"    : 123.45,
///
///      "command" : "dial",   // accept, start, reject, ...
///      "meeting" : "call-7f3a9b2c",
///      ...
///  }
abstract interface class VideoCallCommand implements CallCommand {

  factory VideoCallCommand.create(Mapping dict) => _VideoCallCommand(dict);

}

class _VideoCallCommand extends BaseCallCommand implements VideoCallCommand {
  _VideoCallCommand(super.dict);

  _VideoCallCommand.fromAction(String action, ID meeting, List<ID> members)
      : super.fromType(CallCommand.VIDEO_CALL, action: action, meeting, members);

}

//
//  Factory
//

extension VideoCallExtension on MessageExtensions {

  VideoCallCommandFactory get videoCallFactory => _videoCallCommandFactory;

}

VideoCallCommandFactory _videoCallCommandFactory = VideoCallCommandFactory();

class VideoCallCommandFactory {

  /// 'dial' - the caller rings the callee: the meeting ID (a temporary
  /// Polylogue ID derived from the caller's meta.seed = 'call-xxxx'), the two
  /// bare member IDs in order [initiator, receiver], the caller's own
  /// port info, and the PROPOSED video params (local capability probe result;
  /// signaling.md section 1).
  VideoCallCommand dial(ID meeting, List<ID> members, {
    required List<Map> bridges,
    required List<Map> sockets,
    required Map media,
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_DIAL, meeting, members);
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    content['media'] = media;
    return content;
  }

  /// 'accept' - the callee answers with its own port info and the CONFIRMED
  /// video params: the dial proposal intersected with the local capability
  /// (either side without Opus => 'pcm16'); both sides follow it
  /// (signaling.md section 2).
  VideoCallCommand accept(ID meeting, List<ID> members, {
    required List<Map> bridges,
    required List<Map> sockets,
    required Map media,
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_ACCEPT, meeting, members);
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    content['media'] = media;
    return content;
  }

  /// 'start' - the caller receives 'accept' and starts the meeting: the
  /// numbered participants (both with terminal - the number is the media nonce's
  /// senderId), the generated meeting key (32 bytes) and the agreed initial
  /// media params {'codec', 'rate', 'channels'} (section 3).
  VideoCallCommand start(ID meeting, List<ID> members, {
    required Map participants,
    required TransportableData meetingKey,
    required Map media,
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_START, meeting, members);
    content['participants'] = participants;
    content['meeting-key'] = meetingKey.serialize();
    content['media'] = media;
    return content;
  }

  /// 'reject' - the callee declines the call (section 4).
  VideoCallCommand reject(ID meeting, List<ID> members) {
    return _VideoCallCommand.fromAction(CallCommand.ACT_REJECT, meeting, members);
  }

  /// 'stranger' - the callee's devices reject a call from a non-friend
  /// automatically (section 10): machine-decided, no user action.
  VideoCallCommand stranger(ID meeting, List<ID> members) {
    return _VideoCallCommand.fromAction(CallCommand.ACT_STRANGER, meeting, members);
  }

  /// 'cancel' - the caller aborts a still-ringing call (section 5).
  VideoCallCommand cancel(ID meeting, List<ID> members) {
    return _VideoCallCommand.fromAction(CallCommand.ACT_CANCEL, meeting, members);
  }

  /// 'bye' - hang up, with the sender-measured talk seconds ('accept' -> 'bye')
  /// so both chat records show the same duration (section 6).
  VideoCallCommand bye(ID meeting, List<ID> members, {
    required num duration
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_BYE, meeting, members);
    content['duration'] = duration;
    return content;
  }

  /// 'busy' - auto reply when the callee is waiting for or in another call
  /// (section 7).
  VideoCallCommand busy(ID meeting, List<ID> members) {
    return _VideoCallCommand.fromAction(CallCommand.ACT_BUSY, meeting, members);
  }

  /// 'update' - mid-call push of my fresh port info after my own re-handshake
  /// (onSelfUpdated, section 8).
  VideoCallCommand update(ID meeting, List<ID> members, {
    required List<Map> bridges,
    required List<Map> sockets,
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_UPDATE, meeting, members);
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    return content;
  }

  /// 'dropped' - machine-decided terminal broadcast (section 9): the
  /// originating device dropped the connection (silence for 30s), so
  /// every other device of both accounts learns the outcome and keeps
  /// a terminal record. The 'duration' (talk seconds
  /// measured by the sending device) keeps the records in sync across
  /// devices.
  VideoCallCommand dropped(ID meeting, List<ID> members, {
    required num duration
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_DROPPED, meeting, members);
    content['duration'] = duration;
    return content;
  }

}
