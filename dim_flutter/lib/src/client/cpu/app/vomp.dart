
import 'package:dim_client/common.dart';
import 'package:dim_client/cpu.dart';
import 'package:dim_client/ok.dart';

import '../../../common/constants.dart';
import '../../../common/protocol/vomp.dart';
import '../../../common/terminal.dart';

/// 'chat.dim.telecon:vomp' signaling handler: forwards every valid
/// command to the app via the kVompCommandArrived notification - the
/// call controller owns the states and the chat records (it knows the
/// call's founder, the records are attributed to it).
class VompHandler extends BaseCustomizedContentHandler {

  @override
  Future<List<Content>> handleAction(CustomizedContent content, ReliableMessage rMsg, Messenger messenger) async {
    final vomp = VompContent.parse(content);
    if (vomp == null) {
      // unknown act / malformed signaling
      assert(false, 'vomp command error: ${content.action}, $content, sender: ${rMsg.sender}');
      return await super.handleAction(content, rMsg, messenger);
    }
    // post notification: 'sender' is the DRESSED sender ID
    // ("name@address/terminal" - the station stamps the sending device's
    // terminal in the 'from' field), so the receiver knows which device
    // the signaling came from
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kVompCommandArrived, this, {
      'sender': rMsg.sendFrom,
      'action': vomp.action,
      'meeting': vomp.meeting,
      'content': vomp,
    });
    // OK
    String text = 'meeting command received.';
    return respondReceipt(text, envelope: rMsg.envelope, content: content);
  }

}
