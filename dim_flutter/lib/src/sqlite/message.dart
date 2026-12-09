
import 'package:dim_client/ok.dart';
import 'package:dim_client/common.dart';

import '../common/dbi/message.dart';
import '../common/constants.dart';
import '../common/protocol/call.dart';

import 'helper/error.dart';
import 'helper/sqlite.dart';


///
///  Store messages
///
///     file path: '{sdcard}/Android/data/chat.dim.sechat/files/.dkd/msg.db'
///


class MessageDatabase extends DatabaseConnector {
  MessageDatabase() : super(name: dbName, directory: '.dkd', version: dbVersion,
      onCreate: (db, version) async {
        // conversation
        await _createConversationTable(db);
        // instant message
        await _createInstantMessageTable(db);
        // message traces
        await DatabaseConnector.createTable(db, tTrace, fields: [
          "id INTEGER PRIMARY KEY AUTOINCREMENT",
          "cid VARCHAR(96) NOT NULL",
          "sender VARCHAR(96) NOT NULL",
          "sn INTEGER NOT NULL",
          "signature VARCHAR(8)",  // last 8 characters
          "trace TEXT NOT NULL",
        ]);
        await DatabaseConnector.createIndex(db, tTrace,
          name: 'trace_index', columns: ['sender'],
        );
        // reliable message
      }, onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          // add column 'mentioned' for conversation
          await DatabaseConnector.addColumn(db, tChatBox, name: 'mentioned', type: 'INTEGER');
        }
        if (oldVersion < 3) {
          // add column 'uid' for conversation, message
          await _upgradeConversationTableForUID(db);
          await _upgradeInstantMessageTableForUID(db);
        }
      });

  // conversation
  static Future<void> _createConversationTable(Database db) async {
    await DatabaseConnector.createTable(db, tChatBox, fields: [
      "id INTEGER PRIMARY KEY AUTOINCREMENT",
      "uid VARCHAR(96) NOT NULL",  // current user
      "cid VARCHAR(96) NOT NULL",
      "unread INTEGER",            // count of unread messages
      "last VARCHAR(128)",         // desc of last message
      "time INTEGER",              // time of last message (seconds)
      "mentioned INTEGER",         // sn
    ]);
    await DatabaseConnector.createIndex(db, tChatBox, unique: true,
      name: 'uid_cid_unique', columns: ['uid', 'cid'],
    );
  }
  static Future<void> _upgradeConversationTableForUID(Database db) async {
    String tempTable = '${tChatBox}_old';
    // 1. rename old table
    await DatabaseConnector.renameTable(db, tempTable, fromTable: tChatBox);
    // 2. create new table
    await _createConversationTable(db);
    // 3. copy old records
    await DatabaseConnector.copyTable(db, tChatBox,
      columns: ["id", "uid", "cid", "unread", "last", "time", "mentioned"],
      fromColumns: ["id", "''", "cid", "unread", "last", "time", "mentioned"],
      fromTable: tempTable,
    );
    // INSERT INTO $tChatBox (id, uid, cid, unread, last, time, mentioned}
    // SELECT id, '', cid, unread, last, time, mentioned FROM $tempTable

    // 4. drop old table
    await DatabaseConnector.dropTable(db, tempTable);
  }

  // instant message
  static Future<void> _createInstantMessageTable(Database db) async {
    await DatabaseConnector.createTable(db, tInstantMessage, fields: [
      "id INTEGER PRIMARY KEY AUTOINCREMENT",
      "uid VARCHAR(96) NOT NULL",  // current user
      "cid VARCHAR(96) NOT NULL",
      "sender VARCHAR(96)",
      // "receiver VARCHAR(96)",
      "time INTEGER NOT NULL",     // time of message (seconds)
      "type INTEGER",
      "sn INTEGER",
      "signature VARCHAR(8)",      // last 8 characters
      // "content TEXT",
      "msg TEXT NOT NULL",
    ]);
    await DatabaseConnector.createIndex(db, tInstantMessage,
      name: 'uid_cid_index', columns: ['uid', 'cid'],
    );
  }
  static Future<void> _upgradeInstantMessageTableForUID(Database db) async {
    String tempTable = '${tInstantMessage}_old';
    // 1. rename old table
    await DatabaseConnector.renameTable(db, tempTable, fromTable: tInstantMessage);
    // 2. create new table
    await _createInstantMessageTable(db);
    // 3. copy old records
    await DatabaseConnector.copyTable(db, tInstantMessage,
      columns: ["id", "uid", "cid", "sender", "time", "type", "sn", "signature", "msg"],
      fromColumns: ["id", "''", "cid", "sender", "time", "type", "sn", "signature", "msg"],
      fromTable: tempTable,
    );
    // INSERT INTO tInstantMessage (id, uid, cid, sender, time, type, sn, signature, msg}
    // SELECT id, '', cid, sender, time, type, sn, signature, msg FROM $tempTable

    // 4. drop old table
    await DatabaseConnector.dropTable(db, tempTable);
  }

  static const String dbName = 'msg.db';
  static const int dbVersion = 3;

  static const String tChatBox         = 't_conversation';

  static const String tInstantMessage  = 't_message';
  static const String tTrace           = 't_trace';

  static const String tReliableMessage = 't_reliable_message';

}


InstantMessage _extractInstantMessage(ResultSet resultSet, int index) {
  String json = resultSet.getString('msg') ?? '';
  InstantMessage? msg;
  try {
    Map? info = JSONMap.decode(json);
    msg = InstantMessage.parse(info);
  } catch(e, st) {
    Log.error('failed to extract message: $json');
    Log.error('failed to extract message: $e, $st');
  }
  // build error message
  return msg ?? DBErrorPatch.rebuildMessage(json);
}


class InstantMessageTable extends DataTableHandler<InstantMessage> implements InstantMessageDBI {
  InstantMessageTable() : super(MessageDatabase(), _extractInstantMessage);

  static const String _table = MessageDatabase.tInstantMessage;
  // static const List<String> _selectColumns = ["msg"];
  // static const List<String> _selectColumns = ['SUBSTR(msg, 0, 1048576) AS msg'];
  static const List<String> _selectColumns = ['SUBSTR(msg, 0, 1024000) AS msg'];
  static const List<String> _insertColumns = ["uid", "cid", "sender",/* "receiver",*/
    "time", "type", "sn", "signature",/* "content",*/ "msg"];

  @override
  Future<Pair<List<InstantMessage>, int>> getInstantMessages(ID chat, {
    required ID user,
    int start = 0, int? limit,
  }) async {
    ID uid = user.withoutTerminal();
    ID cid = chat.withoutTerminal();
    limit ??= 1024;
    var cond = SQLConditions.compare('uid', '=', uid.toString());
    cond = cond.orCompare('uid', '=', '');
    cond = cond.andCompare('cid', '=', cid.toString());
    List<InstantMessage> messages = await select(_table, columns: _selectColumns,
        conditions: cond, orderBy: 'time DESC', offset: start, limit: limit);
    int remaining = 0;
    if (limit > 0 && limit == messages.length) {
      // TODO: get number of remaining messages
    }
    return Pair(messages, remaining);
  }

  @override
  Future<bool> saveInstantMessage(ID chat, InstantMessage iMsg, {
    required ID user,
  }) async {
    ID uid = user.withoutTerminal();
    ID cid = chat.withoutTerminal();
    ID sender = iMsg.sender.withoutTerminal();
    // String receiver = iMsg.receiver.string;
    int? time = iMsg.time?.millisecondsSinceEpoch;
    if (time == null) {
      time = 0;
    } else {
      time = time ~/ 1000;
    }
    Content content = iMsg.content;
    // check data in content to make sure it doesn't contain a big file
    // that will caused a db error:
    //      DatabaseException(Row too big to fit into CursorWindow ...)
    Map info;
    if (content is FileContent/* && content.containsKey('data')*/) {
      Map body = content.copyMap(false);
      body.remove('data');
      info = iMsg.copyMap(false);
      info['content'] = body;
    } else {
      info = iMsg.toMap().asMap();
    }
    // serializing without 'data'
    String msg = JSON.encode(info);

    String? sig = iMsg.getString('signature');
    if (sig != null) {
      sig = sig.substring(sig.length - 8);
    }

    // check old record
    var cond = SQLConditions.compare('uid', '=', uid.toString());
    cond = cond.orCompare('uid', '=', '');
    cond = cond.andCompare('cid', '=', cid.toString());
    if (content is CallCommand) {
      // call signaling: all messages of one meeting share the dial's sn, and
      // they come from both sides (the caller dials/starts, the callee
      // accepts/bies) - key them by the meeting sn only, so every signaling
      // updates the same record (one call, one record); the record keeps the
      // latest act's own envelope, so its text (mine vs 'by @name') follows
      // the actor; regular messages keep the sender in the key (both sides
      // generate sns independently)
    } else {
      cond = cond.andCompare('sender', '=', sender.toString());
    }
    cond = cond.andCompare('sn', '=', content.sn);
    List<InstantMessage> messages = await select(_table, columns: _selectColumns,
        conditions: cond, limit: 1);

    if (messages.isEmpty) {
      // add new message
      String uid = '';  // TODO: add with current user id
      List values = [uid, cid.toString(), sender.toString(),/* receiver,*/ time, iMsg.type,
        content.sn, sig, /*JSON.encode(content.dictionary),*/ msg];
      if (await insert(_table, columns: _insertColumns, values: values) <= 0) {
        logError('failed to save message: $sender -> $chat');
        return false;
      }
      // post notification
      var nc = NotificationCenter();
      nc.postNotification(NotificationNames.kMessageUpdated, this, {
        'action': 'add',
        'ID': chat,
        'envelope': iMsg.envelope,
        'content': iMsg.content,
        'msg': iMsg,
      });
      return true;
    }

    // check message time
    DateTime? oldTime = messages.last.time;
    DateTime? newTime = iMsg.time;
    if (oldTime != null && newTime != null && newTime.isBefore(oldTime)) {
      logWarning('ignore expired message: $iMsg');
      return false;
    }

    // update old message
    Map<String, dynamic> values = {
      // 'cid': cid.toString(),
      // 'sender': sender.toString(),
      // // 'receiver': receiver.toString(),
      'time': time,
      'type': iMsg.type,
      // 'sn': content.sn,
      'signature': sig,
      // 'content': JSON.encode(content.dictionary),
      'msg': msg,
    };
    if (await update(_table, values: values, conditions: cond) < 1) {
      logError('failed to update message: $sender -> $chat');
      return false;
    }
    // post notification
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kMessageUpdated, this, {
      'action': 'update',
      'ID': chat,
      'envelope': iMsg.envelope,
      'content': iMsg.content,
      'msg': iMsg,
    });
    return true;
  }

  @override
  Future<bool> removeInstantMessage(ID chat, Envelope envelope, Content content, {
    required ID user,
  }) async {
    ID uid = user.withoutTerminal();
    ID cid = chat.withoutTerminal();
    ID sender = envelope.sender.withoutTerminal();
    var cond = SQLConditions.compare('uid', '=', uid.toString());
    cond = cond.orCompare('uid', '=', '');
    cond = cond.andCompare('cid', '=', cid.toString());
    if (content is CallCommand) {
      // call signaling: key by the meeting sn only, same as the save does -
      // the record may have been refreshed by signaling from both sides
    } else {
      cond = cond.andCompare('sender', '=', sender.toString());
    }
    cond = cond.andCompare('sn', '=', content.sn);
    if (await delete(_table, conditions: cond) < 0) {
      logError('failed to remove message: $sender -> $chat');
      return false;
    }
    // post notification
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kMessageUpdated, this, {
      'action': 'remove',
      'ID': chat,
      'envelope': envelope,
      'content': content,
    });
    return true;
  }

  @override
  Future<bool> removeInstantMessages(ID chat, {
    required ID user,
  }) async {
    ID uid = user.withoutTerminal();
    ID cid = chat.withoutTerminal();
    var cond = SQLConditions.compare('uid', '=', uid.toString());
    cond = cond.orCompare('uid', '=', '');
    cond = cond.andCompare('cid', '=', cid.toString());
    if (await delete(_table, conditions: cond) < 0) {
      logError('failed to remove messages: $chat');
      return false;
    }
    // post notification
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kMessageUpdated, this, {
      'action': 'clear',
      'ID': chat,
    });
    return true;
  }

  Future<int> burnMessages(DateTime expired, {
    required ID user,
  }) async {
    ID uid = user.withoutTerminal();
    int time = expired.millisecondsSinceEpoch ~/ 1000;
    var cond = SQLConditions.compare('uid', '=', uid.toString());
    cond = cond.orCompare('uid', '=', '');
    cond = cond.andCompare('time', '<', time);
    int results = await delete(_table, conditions: cond);
    if (results < 0) {
      logError('failed to remove expired messages: $expired');
      return results;
    }
    // post notification
    var nc = NotificationCenter();
    nc.postNotification(NotificationNames.kMessageCleaned, this, {
      'action': 'burn',
      'expired': expired,
      'results': results,
    });
    return results;
  }

}
