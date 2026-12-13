import 'package:flutter/services.dart';

import 'package:dim_client/ok.dart';

import 'audio.dart';
import 'keychain.dart';
import 'session.dart';
import 'transfer.dart';

class ChannelNames {

  static const String audio = "chat.dim/audio";

  static const String session = "chat.dim/session";

  static const String fileTransfer = "chat.dim/ftp";

  static const String database = "chat.dim/db";

}

class ChannelMethods {

  //
  //  Audio Channel
  //
  static const String startRecord        = "startRecord";
  static const String stopRecord         = "stopRecord";
  static const String startPlay          = "startPlay";
  static const String stopPlay           = "stopPlay";

  static const String startCallService   = "startCallService";
  static const String stopCallService    = "stopCallService";

  static const String onRecordFinished   = "onRecordFinished";
  static const String onPlayFinished     = "onPlayFinished";

  //
  //  Session channel
  //
  static const String sendContent        = "sendContent";
  static const String sendCommand        = "sendCommand";

  //
  //  FTP Channel
  //
  static const String getCachesDirectory    = "getCachesDirectory";
  static const String getTemporaryDirectory = "getTemporaryDirectory";

  //
  //  Database Channel Methods
  //
  static const String savePrivateKey             = "savePrivateKey";
  static const String privateKeyForSignature     = "privateKeyForSignature";
  static const String privateKeyForVisaSignature = "privateKeyForVisaSignature";
  static const String privateKeysForDecryption   = "privateKeysForDecryption";

}

class ChannelManager {
  factory ChannelManager() => _instance;
  static final ChannelManager _instance = ChannelManager._internal();
  ChannelManager._internal();

  //
  //  Channels
  //
  final AudioChannel audioChannel = AudioChannel(ChannelNames.audio);
  final SessionChannel sessionChannel = SessionChannel(ChannelNames.session);
  final FileTransferChannel ftpChannel = FileTransferChannel(ChannelNames.fileTransfer);
  final KeychainChannel dbChannel = KeychainChannel(ChannelNames.database);

}

class SafeChannel extends MethodChannel {
  SafeChannel(super.name);

  Future<T?> invoke<T>(String method, Map? arguments) async {
    try {
      return await super.invokeMethod(method, arguments).onError((error, stackTrace) {
        Log.error('failed to invoke method: $error, $stackTrace');
      });
    } catch (e, st) {
      Log.error('channel error: $e, $st');
      return null;
    }
  }

}
