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

// ignore_for_file: constant_identifier_names

abstract interface class CallCommand implements Command {

  /// ContentType
  static const VOICE_CALL = '${0x84}'; // 1000 0100
  static const VIDEO_CALL = '${0x86}'; // 1000 0110

  /// VoMP act names (vomp/signaling.md).
  static const ACT_DIAL     = 'dial';
  static const ACT_ACCEPT   = 'accept';
  static const ACT_START    = 'start';
  static const ACT_REJECT   = 'reject';
  static const ACT_STRANGER = 'stranger';
  static const ACT_CANCEL   = 'cancel';
  static const ACT_BYE      = 'bye';
  static const ACT_BUSY     = 'busy';
  static const ACT_UPDATE   = 'update';
  static const ACT_DROPPED  = 'dropped';

  /// Ringing timeout: a dial that stays the last signaling of the call
  /// past this point renders as no-answer / missed-call (role-dependent),
  /// so the record needs no synthesized content for the timeout.
  static const ringingTimeout = Duration(seconds: 45);
  static const connectingTimeout = Duration(seconds: 32);

  //
  //  Getters
  //

  String get action;     // get 'act'

  /// the meeting ID (a temporary Polylogue ID)
  ID? get meeting;

  /// 'dial': the two bare member IDs [initiator, receiver]
  List<ID>? get members;

  /// 'start': the numbered participants (device IDs with terminal) - the
  /// number is the media nonce's senderId
  Map? get participants;

  /// 'magpie-bridges': where the peer is registered
  List<Map>? get magpieBridges;

  /// 'magpie-sockets': the peer's NAT mappings
  List<Map>? get magpieSockets;

  /// 'start': the generated meeting key (32 bytes)
  TransportableData? get meetingKey;

  /// 'start': optional initial media params (codec / rate / channels)
  Map? get media;

  /// 'bye' / 'dropped': the sender-measured talk seconds
  double? get duration;
}

//
//  Base Implementation
//

class BaseCallCommand extends BaseCommand implements CallCommand {
  BaseCallCommand(super.dict);

  BaseCallCommand.fromType(String msgType, {
    required String action,
    required ID meeting,
  }) : super.fromType(msgType, action) {
    this['app'] = 'chat.dim.telecon';
    this['mod'] = 'vomp';
    this['act'] = action;
    this['meeting'] = meeting.toString();
  }

  @override
  String get action => getString('act') ?? cmd;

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
