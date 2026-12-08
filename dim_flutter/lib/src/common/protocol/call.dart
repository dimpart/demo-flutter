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
  static const ACT_DIAL   = 'dial';
  static const ACT_ACCEPT = 'accept';
  static const ACT_START  = 'start';
  static const ACT_REJECT = 'reject';
  static const ACT_CANCEL = 'cancel';
  static const ACT_BYE    = 'bye';
  static const ACT_BUSY   = 'busy';
  static const ACT_UPDATE = 'update';
  static const ACT_FAILED = 'failed';

  /// synthesized local record (never transmitted, not a wire act)
  static const ACT_RECORD = 'record';

  /// Call end reasons (vomp/signaling.md section 9): the 'failed' act
  /// carries one of these on the wire, the terminal records store them
  /// as the keys translated by the language packs (intl_*.dart).
  static const REASON_NO_ANSWER      = 'no-answer';
  static const REASON_CONNECT_FAILED = 'connect-failed';
  static const REASON_CONNECT_LOST   = 'connect-lost';
  static const REASON_MISSED_CALL    = 'missed-call';
  static const REASON_BUSY           = 'busy';
  static const REASON_CALL_REJECTED  = 'call-rejected';
  static const REASON_CALL_CANCELLED = 'call-cancelled';
  static const REASON_CALL_ENDED     = 'call-ended';
  static const REASON_NON_FRIEND     = 'non-friend-call';

  /// Record display templates: the keys must match the language packs
  /// (each language renders its own punctuation).
  static const TEMPLATE_REJECTED_BY  = 'Call rejected by \${did}';
  static const TEMPLATE_CANCELLED_BY = 'Call cancelled by \${did}';
  static const TEMPLATE_BUSY         = '\${did} is busy now';
  static const TEMPLATE_CALL_ENDED   = 'Call ended (\${duration})';
  static const TEMPLATE_CONNECT_LOST = 'Connection lost (\${duration})';
  static const TEMPLATE_NON_FRIEND   = 'Call request from a non-friend was rejected by \${did}';

  //
  //  Getters
  //

  String get action;     // get 'command'
  String get text;       // get 'text'
  String? get template;  // get 'template'
  Map? get replacements; // get 'replacements'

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

  /// 'bye': the sender-measured talk seconds
  double? get duration;

  /// 'failed': why the call ended without a user action
  /// (no-answer / connect-failed / connect-lost, signaling.md section 9).
  String? get reason;
}

///  Voice call command: {
///      "type"    : 0x84,
///      "sn"      : 12345,
///      "time"    : 123.45,
///
///      "command" : "failed",  // dial, accept, reject, ...
///      "text"    : "connect-failed",
///      ...
///  }
abstract interface class VoiceCallCommand implements CallCommand {

}

///  Video call command: {
///      "type"    : 0x86,
///      "sn"      : 12345,
///      "time"    : 123.45,
///
///      "command" : "failed",  // "dial", "accept", "reject", ...
///      "text"    : "connect-failed",
///      ...
///  }
abstract interface class VideoCallCommand implements CallCommand {

}
