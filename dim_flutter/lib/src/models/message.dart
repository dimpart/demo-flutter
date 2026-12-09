import 'package:get/get.dart';

import 'package:dim_client/ok.dart';
import 'package:dim_client/common.dart';

import '../common/protocol/call.dart';

import 'chat.dart';
import 'chat_group.dart';
import 'msg_tmpl.dart';

abstract class MessageBuilder with Logging {

  // protected
  String getName(ID identifier);

  // protected
  String getNames(Iterable<ID> members) {
    List<String> names = [];
    for (var item in members) {
      names.add(getName(item));
    }
    return names.join(', ');
  }

  /// Check whether this message content should be ignored
  bool isHiddenContent(Content content, ID sender) {
    if (//content is ResetCommand ||
        content is InviteCommand ||
        content is ExpelCommand ||
        content is JoinCommand ||
        content is QuitCommand) {
      // check membership
      ID? group = content.group;
      if (group == null) {
        assert(false, 'group command error: $content');
        return false;
      }
      var chat = GroupInfo.fromID(group);
      if (chat == null) {
        assert(false, 'group not found: $group');
        return false;
      }
      // if group members not loaded yet,
      // here will return false to show the content as default
      return chat.isNotMember;
    }
    return isCommand(content, sender);
  }
  /// Check whether this message content should be a command
  bool isCommand(Content content, ID sender) {
    if (content is CallCommand) {
      // the transport 'update' stays hidden; the other acts render as
      // the call record (phone icon), never as a command label
      return content.action == CallCommand.ACT_UPDATE;
    }
    if (content.containsKey('command')) {
      return true;
    }
    String? text = content['text'];
    if (text != null) {
      // check for text receipts
      if (_checkText(text, [
        'Document not accept',
        'Document not change',
        'Document receive',
        'Failed to decrypt message',
      ])) {
        return true;
      }
    }
    // TODO: other situations?
    return content is Command;
  }

  bool _checkText(String text, List<String> array) {
    for (String prefix in array) {
      if (text.startsWith(prefix)) {
        return true;
      }
    }
    return false;
  }

  String getCallRecordText(CallCommand content, ID sender, {bool mine = false}) {
    try {
      // the record text derives from the act: all call commands are
      // saved now, and the collapsed message shows the last act's text
      return _getCallActText(content, sender, mine: mine);
    } catch (e, st) {
      logError('content error: $e, $content, $st');
      return e.toString();
    }
  }

  /// Derive the record text from the wire signaling: the act plays the
  /// role the recorder used to resolve at save time.
  String _getCallActText(CallCommand content, ID sender, {required bool mine}) {
    String text;
    switch (content.action) {
      case CallCommand.ACT_BYE:
        // the sender-measured talk seconds, same text on both sides
        return 'Call ended (@duration)'.trParams({
          'duration': _formatCallDuration(content.duration),
        });
      case CallCommand.ACT_DROPPED:
        return 'Call dropped (@duration)'.trParams({
          'duration': _formatCallDuration(content.duration),
        });
      case CallCommand.ACT_CANCEL:
        if (mine) {
          return 'Call cancelled'.tr;
        }
        return 'Call cancelled by @name'.trParams({'name': getName(sender)});
      case CallCommand.ACT_STRANGER:
        // auto-rejected as a non-friend: keep it apart from a manual
        // reject
        if (mine) {
          return 'Stranger rejected'.tr;
        }
        return 'Stranger rejected by @name'.trParams({'name': getName(sender)});
      case CallCommand.ACT_REJECT:
        if (mine) {
          return 'Call rejected'.tr;
        }
        return 'Call rejected by @name'.trParams({'name': getName(sender)});
      case CallCommand.ACT_BUSY:
        if (mine) {
          return 'Busy'.tr;
        }
        return '@name is busy now'.trParams({'name': getName(sender)});
      case CallCommand.ACT_DIAL:
        // direction + time derive the outcome: while the ringing
        // timeout has not passed, the record reads as 'calling'; a
        // dial that stays the last signaling afterwards means the
        // call was never answered (no-answer / missed-call by role)
        if (_callTimedOut(content, CallCommand.ringingTimeout)) {
          text = mine ? 'No answer' : 'Missed call';
          return text.tr;
        }
        List<ID> members = content.members;
        if (mine && members.length >= 2) {
          return '${'Calling @name'.trParams({
            'name': getName(members[1])
          })}...';
        }
        return '${'@name is calling'.trParams({
          'name': getName(sender)
        })}...';
      case CallCommand.ACT_ACCEPT:
        if (mine) {
          return 'Call accepted'.tr;
        }
        return 'Call accepted by @name'.trParams({'name': getName(sender)});
      case CallCommand.ACT_START:
        // media setup: while the connecting timeout has not passed, the
        // record reads as 'connecting'; a start that stays the last
        // signaling afterwards means the connection failed
        if (_callTimedOut(content, CallCommand.connectingTimeout)) {
          return 'Connection failed'.tr;
        }
        return '${'Connecting'.tr}...';
      default:
        // unknown acts: no record text
        return '';
    }
  }

  /// Check whether the signaling is older than the given timeout.
  bool _callTimedOut(Content content, Duration timeout) {
    DateTime? sent = content.time;
    if (sent == null) {
      return false;
    }
    return DateTime.now().difference(sent) >= timeout;
  }

  /// format talk seconds: '45s' / '1m 3s' / '1h 2m'
  String _formatCallDuration(double? seconds) {
    if (seconds == null) {
      return '?';
    }
    final total = seconds.round();
    if (total < 60) {
      return '${total}s';
    }
    final minutes = total ~/ 60;
    if (minutes < 60) {
      final sec = total % 60;
      return sec == 0 ? '${minutes}m' : '${minutes}m ${sec}s';
    }
    final hours = minutes ~/ 60;
    final min = minutes % 60;
    return min == 0 ? '${hours}h' : '${hours}h ${min}m';
  }

  String getText(Content content, ID sender, {bool mine = false}) {
    try {
      var template = content['template'];
      var replacements = content['replacements'];
      if (template is String && replacements is Map) {
        return _getTempText(template, replacements);
      }
      if (content is CallCommand) {
        // call signaling renders as the call record (phone icon),
        // never as a command label
        return getCallRecordText(content, sender, mine: mine);
      }
      if (content is Command) {
        return _getCommandText(content, sender);
      }
      return _getContentText(content);
    } catch (e, st) {
      logError('content error: $e, $content, $st');
      return e.toString();
    }
  }

  String _getTempText(String template, Map replacements) {
    logInfo('template: $template');
    replacements.forEach((key, value) {
      // alternate did to name
      if (key == 'ID' || key == 'did' ||
          key == 'sender' || key == 'receiver' ||
          key == 'group' || key == 'gid') {
        ID? identifier = ID.parse(value);
        if (identifier != null) {
          value = getName(identifier);
        }
      }
      // replace value for key
      template = MessageTemplate.replaceTemplate(template, key: key, value: value);
    });
    return template;
  }

  String _getContentText(Content content) {
    String? text = content['text'];
    if (text != null) {
      return text;
    }
    if (content is TextContent) {
      return content.text;
    } else if (content is FileContent) {
      // File: Image, Audio, Video
      if (content is ImageContent) {
        text = '[Image:${content.filename}]';
      } else if (content is AudioContent) {
        text = '[Voice:${content.filename}]';
      } else if (content is VideoContent) {
        text = '[Movie:${content.filename}]';
      } else {
        text = '[File:${content.filename}]';
      }
    } else if (content is PageContent) {
      text = '[URL:${content.title}]';
    } else if (content is NameCard) {
      text = '[NameCard:${content.name}]';
    } else if (content is CustomizedContent) {
      // var app = content.application;
      var app = content.getString('app');
      var mod = content.module;
      var act = content.action;
      text = '[Customized:app=$app,mod=$mod,act=$act]';
      // if (content['format'] == null) {
      //   text = '## Customized Content\n'
      //       '* app = "$app"\n'
      //       '* mod = "$mod"\n'
      //       '* act = "$act"\n';
      //   content['format'] = 'markdown';
      // }
    } else if (content is ArrayContent) {
      // assert(false, 'ArrayContent should be saved one by one');
      text = _getArrayContentText(content.contents);
    } else {
      text = "Current version doesn't support this message type: ${content.type}.";
    }
    // store message text
    content['text'] = text;
    return text;
  }

  String _getArrayContentText(List<Content> contents) {
    if (contents.isEmpty) {
      return 'Array content empty.';
    }
    List<String> lines = [];
    for (Content item in contents) {
      lines.add(_getContentText(item));
    }
    return lines.join('\n');
  }

  String _getCommandText(Command content, ID sender) {
    String? text = content['text'];
    if (text != null) {
      return text;
    }
    if (content is GroupCommand) {
      text = _getGroupCommandText(content, sender);
    // } else if (content is HistoryCommand) {
    //   // TODO: process history command
    } else if (content is LoginCommand) {
      text = _getLoginCommandText(content, sender);
    } else {
      text = "Current version doesn't support this command: ${content.cmd}.";
    }
    // store message text
    content['text'] = text;
    return text;
  }

  //-------- System commands

  String _getLoginCommandText(LoginCommand content, ID sender) {
    ID identifier = content.identifier;
    String name = getName(identifier);
    var station = content.station;
    return '$name login: $station';
  }

  //...

  //-------- Group Commands

  String _getGroupCommandText(GroupCommand content, ID sender) {
    if (content is ResetCommand) {
      return _getResetCommandText(content, sender);
    } else if (content is InviteCommand) {
      return _getInviteCommandText(content, sender);
    } else if (content is ExpelCommand) {
      return _getExpelCommandText(content, sender);
    } else if (content is JoinCommand) {
      return _getJoinCommandText(content, sender);
    } else if (content is QuitCommand) {
      return _getQuitCommandText(content, sender);
    }
    // ...
    return 'Unsupported group command: @cmd'.trParams({
      'cmd': content.cmd,
    });
  }

  String _getResetCommandText(ResetCommand content, ID sender) {
    String commander = getName(sender);
    return '"@commander" reset group'.trParams({
      'commander': commander,
    });
  }

  String _getJoinCommandText(JoinCommand content, ID sender) {
    String commander = getName(sender);
    return '"@commander" join group'.trParams({
      'commander': commander,
    });
  }

  String _getQuitCommandText(QuitCommand content, ID sender) {
    String commander = getName(sender);
    return '"@commander" left group'.trParams({
      'commander': commander,
    });
  }

  String _getInviteCommandText(InviteCommand content, ID sender) {
    String commander = getName(sender);
    var someone = ID.parse(content['member']);
    var members = content.members;
    if (members == null || members.isEmpty) {
      assert(someone != null, 'failed to get group member: $content');
      members = null;
    } else if (members.length == 1) {
      someone = members[0];
      members = null;
    } else {
      assert(someone == null, 'group member error: $content');
      someone = null;
    }
    if (members != null) {
      return '"@commander" invite "@members"'.trParams({
      'commander': commander,
      'members': getNames(members),
      });
    } else if (someone != null) {
      return '"@commander" invite "@member"'.trParams({
      'commander': commander,
      'member': getName(someone),
      });
    } else {
      assert(false, 'should not happen: $content');
      return 'Invite command error'.tr;
    }
  }

  String _getExpelCommandText(ExpelCommand content, ID sender) {
    String commander = getName(sender);
    var someone = ID.parse(content['member']);
    var members = content.members;
    if (members == null || members.isEmpty) {
      assert(someone != null, 'failed to get group member: $content');
      members = null;
    } else if (members.length == 1) {
      someone = members[0];
      members = null;
    } else {
      assert(someone == null, 'group member error: $content');
      someone = null;
    }
    if (members != null) {
      return '"@commander" expel "@members"'.trParams({
        'commander': commander,
        'members': getNames(members),
      });
    } else if (someone != null) {
      return '"@commander" expel "@member"'.trParams({
        'commander': commander,
        'member': getName(someone),
      });
    } else {
      assert(false, 'should not happen: $content');
      return 'Expel command error'.tr;
    }
  }

}

/// Default Builder
class DefaultMessageBuilder extends MessageBuilder {
  factory DefaultMessageBuilder() => _instance;
  static final DefaultMessageBuilder _instance = DefaultMessageBuilder._internal();
  DefaultMessageBuilder._internal();

  @override
  String getName(ID identifier) {
    Conversation? chat = Conversation.fromID(identifier);
    if (chat == null) {
      logWarning('failed to get conversation: $identifier');
      return Anonymous.getName(identifier);
    }
    return chat.name;
  }

}
