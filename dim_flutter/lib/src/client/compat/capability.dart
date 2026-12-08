
import 'package:dim_client/common.dart';

import '../../common/protocol/call.dart';


/// Feature capability declared in the visa document ('caps' property).
///
/// Every device maintains its own visa copy, so the declaration is
/// per-device: it says which features the client on this device supports.
/// The value is a list of ANS-style names, e.g.:
///
///     "caps": ["chat.dim.telecon"]
///
/// The 'caps' list is explicit-yes: absence of the whole field means a
/// legacy client, and absence of a name in the list means not mentioned.
/// Both cases fall back to [byDefault] of each capability.
class Capability {
  const Capability(this.name, {this.byDefault = false});

  /// ANS-style name, e.g. 'chat.dim.telecon'
  final String name;

  /// Default check result when the name is not mentioned:
  /// - the peer's visa has no 'caps' field (legacy client)
  /// - the name is not in the list
  final bool byDefault;

  /// Check whether these documents declare this capability.
  ///
  /// A user may have several visa copies (one per device), and a call
  /// invitation will be routed to all online devices, so any copy
  /// declaring the capability is enough. Returns false when no documents
  /// supplied (nothing to verify).
  bool supportedOn(List<Document> docs) {
    for (Document doc in docs) {
      if (doc is Visa && _check(doc)) {
        return true;
      }
    }
    return false;
  }

  // private
  bool _check(Visa visa) {
    List? caps = visa.getProperty('caps');
    if (caps == null) {
      // legacy client, nothing declared
      return byDefault;
    }
    if (caps.contains(name)) {
      return true;
    }
    // not mentioned in the list
    return byDefault;
  }

  /// Declare this capability in the list if absent.
  void declareIn(List caps) {
    if (!caps.contains(name)) {
      caps.add(name);
    }
  }

}


/// Predefined capabilities ('caps' in visa document)
class Caps {

  /// Voice call support: 'chat.dim.telecon'
  static const Capability telecon = Capability('chat.dim.telecon');

}
