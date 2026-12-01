
import 'package:dim_client/common.dart';

/// Message direction helpers: when relaying, the station stamps every
/// message with the SENDER's terminal in the 'from' field (MAIL FROM,
/// "/{terminal}"), and with the targeted receiver in the 'rcpt' field
/// (RCPT TO, "name@address/terminal") when the message was addressed to
/// one specific device. The envelope's sender/receiver stay bare user
/// IDs, so these helpers resolve the actual direction beyond them:
///
///   - [sendFrom]:    which device sent this message (dressed ID);
///   - [fromTerminal]: that sender terminal, null when unknown or when
///     the message is an echo of my own device;
///   - [rcptTo]:      which device it was addressed to.
extension MessageDirectionExt on Message {

  /// The sender's terminal carried in the 'from' field ("/{terminal}"),
  /// or null when the field is absent, has no terminal part, or the
  /// message was sent by my own device (its terminal matches mine -
  /// an echo of the local user).
  String? get fromTerminal {
    String? fromWhere = getString('from');
    if (fromWhere == null) {
      return null;
    }
    int pos = fromWhere.indexOf('/');
    if (pos < 0) {
      return null;
    }
    String terminal = fromWhere.substring(pos + 1);
    if (terminal == SysEnv().terminal) {
      return null;
    }
    return terminal;
  }

  /// The dressed sender ID: "name@address/terminal" when the station
  /// stamped the sender's terminal, the bare envelope sender otherwise.
  ID get sendFrom {
    String? fromWhere = fromTerminal;
    if (fromWhere == null) {
      return sender;
    }
    return sender.withTerminal(fromWhere);
  }

  /// The targeted receiver ID: the 'rcpt' field (RCPT TO) when the
  /// message was addressed to one specific device, the bare envelope
  /// receiver otherwise.
  ID get rcptTo {
    ID? toWhom;
    String? rcpt = getString('rcpt');
    if (rcpt != null) {
      toWhom = ID.parse(rcpt);
      if (toWhom != null) {
        return toWhom;
      }
      assert(false, 'rcpt error: "$rcpt"');
    }
    return receiver;
  }

}
