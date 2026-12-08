
import 'package:dim_client/common.dart';
import 'package:dim_client/ok.dart';

import '../../../common/constants.dart';
import '../../../common/protocol/call.dart';
import '../../../common/terminal.dart';

/// Voice/video call signaling handler (ContentType 0x84/0x86): forwards
/// every valid command to the app via the kVompCommandArrived
/// notification - the call controller owns the states and the chat
/// records (it knows the call's founder, the records are attributed to
/// it).
class CallCommandProcessor extends BaseContentProcessor {
  CallCommandProcessor(super.facebook, super.messenger);

  @override
  Future<List<Content>> processContent(Content content, ReliableMessage rMsg) async {
    // the caller reaches this processor only via the content factory
    // (ContentType 0x84/0x86), so the cast cannot fail
    assert(content is CallCommand, 'call command error: $content');
    final call = content as CallCommand;
    // post notification: 'sender' is the DRESSED sender ID
    // ("name@address/terminal" - the station stamps the sending device's
    // terminal in the 'from' field), so the receiver knows which device
    // the signaling came from
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kVompCommandArrived, this, {
      'sender': rMsg.sendFrom,
      'action': call.action,
      'meeting': call.meeting,
      'content': call,
    });
    // OK: no response
    return [];
  }

}
