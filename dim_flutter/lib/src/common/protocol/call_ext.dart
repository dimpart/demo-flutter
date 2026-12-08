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

extension CallCommandExtension on MessageExtensions {

  VoiceCallCommandFactory get voiceCallFactory => _voiceCallCommandFactory;
  VideoCallCommandFactory get videoCallFactory => _videoCallCommandFactory;

}

VoiceCallCommandFactory _voiceCallCommandFactory = VoiceCallCommandFactory();
VideoCallCommandFactory _videoCallCommandFactory = VideoCallCommandFactory();

class VoiceCallCommandFactory {

  VoiceCallCommand create(Mapping dict) => _VoiceCallCommand(dict);

  /// 'dial' - the caller rings the callee: the meeting ID (a temporary
  /// Polylogue ID derived from the caller's meta.seed = 'call-xxxx'), the two
  /// bare member IDs in order [initiator, receiver], the caller's own
  /// port info, and the PROPOSED audio params (local capability probe result;
  /// signaling.md section 1).
  VoiceCallCommand dial(ID meeting, {
    required List<ID> members,
    required List<Map> bridges,
    required List<Map> sockets,
    required Map media,
  }) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_DIAL);
    content['meeting'] = meeting.toString();
    content['members'] = ID.revert(members);
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    content['media'] = media;
    return content;
  }

  /// 'accept' - the callee answers with its own port info and the CONFIRMED
  /// audio params: the dial proposal intersected with the local capability
  /// (either side without Opus => 'pcm16'); both sides follow it
  /// (signaling.md section 2).
  VoiceCallCommand accept(ID meeting, {
    required List<Map> bridges,
    required List<Map> sockets,
    required Map media,
  }) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_ACCEPT);
    content['meeting'] = meeting.toString();
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    content['media'] = media;
    return content;
  }

  /// 'start' - the caller receives 'accept' and starts the meeting: the
  /// numbered participants (both with terminal - the number is the media nonce's
  /// senderId), the generated meeting key (32 bytes) and the agreed initial
  /// media params {'codec', 'rate', 'channels'} (section 3).
  VoiceCallCommand start(ID meeting, {
    required Map participants,
    required TransportableData meetingKey,
    required Map media,
  }) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_START);
    content['meeting'] = meeting.toString();
    content['participants'] = participants;
    content['meeting-key'] = meetingKey.serialize();
    content['media'] = media;
    return content;
  }

  /// 'reject' - the callee declines the call (section 4); an optional
  /// 'reason' explains an automatic rejection (e.g. the caller is not a
  /// friend, so the callee's devices reject at once).
  VoiceCallCommand reject(ID meeting, {String? reason}) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_REJECT);
    content['meeting'] = meeting.toString();
    if (reason != null) {
      content['reason'] = reason;
    }
    return content;
  }

  /// 'cancel' - the caller aborts a still-ringing call (section 5).
  VoiceCallCommand cancel(ID meeting) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_CANCEL);
    content['meeting'] = meeting.toString();
    return content;
  }

  /// 'bye' - hang up, with the sender-measured talk seconds ('accept' -> 'bye')
  /// so both chat records show the same duration (section 6).
  VoiceCallCommand bye(ID meeting, {required num duration}) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_BYE);
    content['meeting'] = meeting.toString();
    content['duration'] = duration;
    return content;
  }

  /// 'busy' - auto reply when the callee is waiting for or in another call
  /// (section 7).
  VoiceCallCommand busy(ID meeting) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_BUSY);
    content['meeting'] = meeting.toString();
    return content;
  }

  /// 'update' - mid-call push of my fresh port info after my own re-handshake
  /// (onSelfUpdated, section 8).
  VoiceCallCommand update(ID meeting, {
    required List<Map> bridges,
    required List<Map> sockets,
  }) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_UPDATE);
    content['meeting'] = meeting.toString();
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    return content;
  }

  /// 'failed' - machine-decided terminal broadcast (section 9): the
  /// originating device could not deliver a user-action signaling
  /// (no-answer / connect-failed / connect-lost), so every other device
  /// of both accounts learns the outcome and keeps a terminal record.
  /// An optional 'duration' (the talk seconds measured by the sending
  /// device) keeps the lost-connection records in sync across devices.
  VoiceCallCommand failed(ID meeting, {required String reason, double? duration}) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_FAILED);
    content['reason'] = reason;
    if (duration != null) {
      content['duration'] = duration;
    }
    return content;
  }

  /// Synthesized local record of a call (never transmitted): the chat
  /// box renders it with a phone icon; 'text' is the record key
  /// translated by the language packs, 'template'/'replacements' refine
  /// the display (e.g. 'Call ended (duration)').
  VoiceCallCommand record({required String text, String? template, Map? replacements}) {
    final content = _VoiceCallCommand.fromAction(CallCommand.ACT_RECORD);
    content['text'] = text;
    if (template != null) {
      content['template'] = template;
    }
    if (replacements != null) {
      content['replacements'] = replacements;
    }
    return content;
  }

}

class VideoCallCommandFactory {

  VideoCallCommand create(Mapping dict) => _VideoCallCommand(dict);

  /// 'dial' - the caller rings the callee: the meeting ID (a temporary
  /// Polylogue ID derived from the caller's meta.seed = 'call-xxxx'), the two
  /// bare member IDs in order [initiator, receiver], the caller's own
  /// port info, and the PROPOSED audio params (local capability probe result;
  /// signaling.md section 1).
  VideoCallCommand dial(ID meeting, {
    required List<ID> members,
    required List<Map> bridges,
    required List<Map> sockets,
    required Map media,
  }) {
    final content = _VideoCallCommand.fromAction(CallCommand.ACT_DIAL);
    content['meeting'] = meeting.toString();
    content['members'] = ID.revert(members);
    content['magpie-bridges'] = bridges;
    content['magpie-sockets'] = sockets;
    content['media'] = media;
    return content;
  }

  // TODO: other factories

}

//
//  Implementations
//

class _BaseCallCommand extends BaseCommand implements CallCommand {
  _BaseCallCommand(super.dict);

  _BaseCallCommand.fromType(String msgType, String action)
      : super.fromType(msgType, action);

  @override
  String get action => getString('action') ?? cmd;

  @override
  String get reason => getString('reason') ?? text;

  @override
  String get text => getString('text') ?? '';

  @override
  String? get template => getString('template');

  @override
  Map? get replacements {
    final dict = this['replacements'];
    if (dict is! Map) {
      assert(dict == null, 'replacements error: $dict');
      return null;
    }
    return dict;
  }

  @override
  ID? get meeting => ID.parse(getString('meeting'));

  @override
  List<ID>? get members {
    final array = this['members'];
    if (array is! List) {
      assert(array == null, 'members error: $array');
      return null;
    }
    return ID.convert(array);
  }

  @override
  Map? get participants {
    final info = this['participants'];
    if (info is! Map) {
      assert(info == null, 'participants info error: $info');
      return null;
    }
    return info;
  }

  @override
  List<Map>? get magpieBridges {
    final array = this['magpie-bridges'];
    if (array is! List) {
      assert(array == null, 'magpie-bridges error: $array');
      return null;
    }
    // JSON round-trip turns 'List<Map>' into 'List<dynamic>'
    return array.whereType<Map>().toList();
  }

  @override
  List<Map>? get magpieSockets {
    final array = this['magpie-sockets'];
    if (array is! List) {
      assert(array == null, 'magpie-sockets error: $array');
      return null;
    }
    return array.whereType<Map>().toList();
  }

  @override
  TransportableData? get meetingKey {
    var ted = _meetingKey;
    if (ted == null) {
      ted = TransportableData.parse(this['meeting-key']);
      _meetingKey = ted;
    }
    return ted;
  }
  TransportableData? _meetingKey;

  @override
  Map? get media {
    final info = this['media'];
    if (info is! Map) {
      assert(info == null, 'meta info error: $info');
      return null;
    }
    return info;
  }

  @override
  double? get duration => getDouble('duration');

}

class _VoiceCallCommand extends _BaseCallCommand implements VoiceCallCommand {
  _VoiceCallCommand(super.dict);

  _VoiceCallCommand.fromAction(String action)
      : super.fromType(CallCommand.VOICE_CALL, action) {
    this['app'] = 'chat.dim.telecon';
    this['mod'] = 'vomp';
    this['act'] = action;
  }

}

class _VideoCallCommand extends _BaseCallCommand implements VideoCallCommand {
  _VideoCallCommand(super.dict);

  _VideoCallCommand.fromAction(String action)
      : super.fromType(CallCommand.VIDEO_CALL, action) {
    this['app'] = 'chat.dim.telecon';
    this['mod'] = 'vomp';
    this['act'] = action;
  }

}
