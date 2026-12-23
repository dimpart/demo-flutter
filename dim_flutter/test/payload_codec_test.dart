import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dim_flutter/src/dim_vomp.dart';

/// A deterministic stand-in for the native libopus: the 'packet' is the
/// s16le sample bytes prefixed with a TOC byte (RFC 6716, 3.1:
/// {config(5) | s(1) | c(2)}, the s bit marks stereo), so the TOC checks
/// of the codec are exercised too.
class FakeOpusGateway implements OpusGateway {
  FakeOpusGateway({int? toc, this.oversized = false, this.fail = false,
      this.sampleRate = 16000, this.channels = 1})
      : toc = toc ?? 0x00;

  int toc;
  bool oversized;
  bool fail;
  final int sampleRate;
  final int channels;

  /// how many times [conceal] was called (PLC frames requested)
  int concealCalls = 0;

  @override
  Uint8List? encode(Int16List pcm) {
    if (fail) {
      return null;
    }
    if (oversized) {
      return Uint8List(1000); // > maxCiphertextLength (992)
    }
    final bytes = Uint8List(1 + pcm.length * 2);
    bytes[0] = toc;
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < pcm.length; ++i) {
      view.setInt16(1 + i * 2, pcm[i], Endian.little);
    }
    return bytes;
  }

  @override
  Int16List? decode(Uint8List packet) {
    if (fail) {
      return null;
    }
    final samples = Int16List((packet.length - 1) ~/ 2);
    final view = ByteData.sublistView(packet);
    for (var i = 0; i < samples.length; ++i) {
      samples[i] = view.getInt16(1 + i * 2, Endian.little);
    }
    return samples;
  }

  @override
  Int16List? conceal() {
    concealCalls += 1;
    if (fail) {
      return null;
    }
    // distinctive marker samples: never equal to the encoded PCM payload
    final count = sampleRate * 20 ~/ 1000 * channels;
    return Int16List(count)..fillRange(0, count, 0x2222);
  }

  @override
  void destroy() {}
}

const int initiator = 1; // my side
const int receiver = 2; // the peer

Uint8List _key(int filler) =>
    Uint8List.fromList(List<int>.filled(32, filler));

/// a 20ms PCM16 frame at [sampleRate] x [channels] with a rising pattern
Uint8List _pcm(int sampleRate, int channels) {
  final bytes = Uint8List(sampleRate * 20 ~/ 1000 * channels * 2);
  for (var i = 0; i < bytes.length; ++i) {
    bytes[i] = i & 0xFF;
  }
  return bytes;
}

PayloadCodec _codec({
  int localId = initiator,
  OpusGatewayFactory? factory,
}) {
  final codec = PayloadCodec(
    localId: localId,
    keys: {1: _key(0x11), 2: _key(0x22)},
    opusFactory: factory ??
        (({required int sampleRate, required int channels}) => null),
  );
  return codec;
}

/// craft a payload by hand (full control over nonce fields)
Uint8List _craft({
  required int senderId,
  required int timestamp,
  required int counter,
  Uint8List? plaintext,
  int codec = PayloadFormat.codecPcm,
  int rate = 4,
  int channels = 1,
  Uint8List? key,
}) {
  final aad = PayloadFormat.buildAad(codec: codec, rate: rate, channels: channels);
  final nonce = PayloadFormat.buildNonce(
      senderId: senderId, timestamp: timestamp, counter: counter);
  final ciphertext =
      HkdfSha256.encrypt(plaintext ?? Uint8List(0), key: key ?? _key(0x11),
          nonce: nonce, aad: aad);
  final payload = Uint8List(16 + ciphertext.length);
  payload.setRange(0, 4, aad);
  payload.setRange(4, 16, nonce);
  payload.setRange(16, payload.length, ciphertext);
  return payload;
}

void main() {
  test('AAD: 4-byte layout with big-endian bit fields', () {
    final aad = PayloadFormat.buildAad(
        codec: PayloadFormat.codecOpus, rate: 4, channels: 1);
    expect(aad.length, 4);
    expect(aad[0], 0x41); // 'A' = audio
    expect(aad[1], 0x4F); // 'O' = Opus
    expect(aad[2], 0x45); // 'E' = AES-256-GCM
    expect(aad[3], 0x04); // rsv=0, ch=0 (mono), rate=4 (16 kHz)
    final stereo = PayloadFormat.buildAad(
        codec: PayloadFormat.codecPcm, rate: 12, channels: 2);
    expect(stereo[3], 0x1C); // ch=1 (stereo), rate=12 (48 kHz)
  });

  test('nonce: senderId || timestamp || counter, big-endian', () {
    final nonce = PayloadFormat.buildNonce(
        senderId: 2, timestamp: 0x11223344, counter: 0x55667788);
    expect(nonce.length, 12);
    expect(nonce[0], 0x00);
    expect(nonce[3], 0x02);
    expect(nonce[4], 0x11);
    expect(nonce[7], 0x44);
    expect(nonce[8], 0x55);
    expect(nonce[11], 0x88);
  });

  test('PCM16 pass-through round-trip (fallback after init failure)', () async {
    final tx = _codec(localId: initiator);
    expect(await tx.init(), isFalse); // no native lib => fuse blown

    final pcm = _pcm(16000, 1);
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNotNull);
    expect(payload![1], PayloadFormat.codecPcm); // codec='P' declared in AAD

    final rx = _codec(localId: receiver);
    await rx.init();
    final frame = rx.decodeFrame(payload);
    expect(frame, isNotNull);
    expect(frame!.pcm, equals(pcm));
    expect(frame.sampleRate, 16000);
    expect(frame.channels, 1);
    expect(frame.senderId, initiator);
    expect(frame.time.millisecondsSinceEpoch,
        closeTo(DateTime.now().millisecondsSinceEpoch, 5000));
  });

  test('mirror policy: authenticated PCM16 packet downgrades the outbound codec',
      () async {
    // a codec with a WORKING fake opus path
    final tx = PayloadCodec(
      localId: initiator,
      keys: {1: _key(0x11), 2: _key(0x22)},
      opusFactory:
          ({required int sampleRate, required int channels}) => FakeOpusGateway(),
    );
    expect(await tx.init(), isTrue); // opus path ready

    // before any peer observation: outbound declares 'O'
    final pcm = _pcm(16000, 1);
    final opusPayload = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(opusPayload![1], PayloadFormat.codecOpus);

    // the peer (fuse blown) sends an authenticated PCM16 KEEPALIVE - even
    // this advertises its capability via the AAD
    final rx = _codec(localId: receiver);
    expect(await rx.init(), isFalse);
    final pcmKeepalive = rx.encodeFrame(VoiceFrame(
      pcm: Uint8List(0), sampleRate: 16000, channels: 1,
      senderId: receiver, time: DateTime.now(),
    ));
    expect(pcmKeepalive![1], PayloadFormat.codecPcm);
    final frame = tx.decodeFrame(pcmKeepalive);
    expect(frame, isNotNull);
    expect(frame!.pcm, isEmpty); // KEEPALIVE restored, capability observed

    // from now on the outbound mirrors the peer's PCM16
    final downgraded = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(downgraded![1], PayloadFormat.codecPcm);

    // a future version that recovers Opus mid-call advertises 'O' again
    // (authenticated KEEPALIVE) - the old app follows it back; the nonce
    // is hand-crafted to match the room's cursor (the next counter)
    final opusKeepalive = _craft(
      senderId: receiver,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 10,
      counter: 2,
      plaintext: Uint8List(0),
      codec: PayloadFormat.codecOpus,
      key: _key(0x22),
    );
    expect(tx.decodeFrame(opusKeepalive), isNotNull);

    final restored = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(restored![1], PayloadFormat.codecOpus);
  });

  test('KEEPALIVE: empty pcm => a 32-byte payload with empty plaintext',
      () async {
    final tx = _codec(localId: initiator);
    await tx.init();
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: Uint8List(0), sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNotNull);
    expect(payload!.length, 32);

    final rx = _codec(localId: receiver);
    await rx.init();
    final frame = rx.decodeFrame(payload);
    expect(frame, isNotNull);
    expect(frame!.pcm, isEmpty);
    expect(frame.senderId, initiator);
  });

  test('packets shorter than 32 bytes are dropped', () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    expect(rx.decodeFrame(Uint8List(31)), isNull);
    expect(rx.decodeFrame(Uint8List(0)), isNull);
  });

  test('unknown codec / cipher are dropped', () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    final pcm = _pcm(16000, 1);
    final good = _craft(
        senderId: initiator, timestamp: 1000, counter: 1, plaintext: pcm);
    expect(rx.decodeFrame(good), isNotNull);

    final badCodec = Uint8List.fromList(good);
    badCodec[1] = 0x48; // 'H' - not assigned yet
    expect(rx.decodeFrame(badCodec), isNull);

    final badCipher = Uint8List.fromList(good);
    badCipher[2] = 0x43; // 'C' - ChaCha20-Poly1305 not supported in v1
    expect(rx.decodeFrame(badCipher), isNull);
  });

  test('illegal rate / channels values are dropped', () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    for (var rate in [0, 1, 3, 5, 7, 11, 13, 15]) {
      final payload = _craft(
          senderId: initiator, timestamp: 2000, counter: rate,
          plaintext: _pcm(16000, 1), rate: rate);
      expect(rx.decodeFrame(payload), isNull, reason: 'rate=$rate');
    }
    final payload =
        _craft(senderId: initiator, timestamp: 2001, counter: 1,
            plaintext: _pcm(16000, 1), channels: 4);
    expect(rx.decodeFrame(payload), isNull); // ch=3 reserved
  });

  test('reflection guard: own senderId on the wire is dropped', () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    // a packet sent by myself (senderId == localId == 2) echoes back
    final payload = _craft(
        senderId: receiver, timestamp: 3000, counter: 1,
        plaintext: _pcm(16000, 1), key: _key(0x22));
    expect(rx.decodeFrame(payload), isNull);
  });

  test('waiting room: counter must strictly increase, duplicates drop',
      () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    final pcm = _pcm(16000, 1);

    final first = _craft(
        senderId: initiator, timestamp: 5000, counter: 7, plaintext: pcm);
    expect(rx.decodeFrame(first), isNotNull);

    // the exact same packet again => replay
    expect(rx.decodeFrame(first), isNull);

    // a fresh packet with the same counter => duplicate slot, dropped
    final duplicate = _craft(
        senderId: initiator, timestamp: 5001, counter: 7, plaintext: pcm);
    expect(rx.decodeFrame(duplicate), isNull);

    // the next counter goes through, and becomes the new floor
    final next = _craft(
        senderId: initiator, timestamp: 5001, counter: 8, plaintext: pcm);
    expect(rx.decodeFrame(next), isNotNull);
    final regress = _craft(
        senderId: initiator, timestamp: 5001, counter: 8, plaintext: pcm);
    expect(rx.decodeFrame(regress), isNull);
  });

  test('waiting room: out-of-order frames depart once the gap fills',
      () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    final pcm = _pcm(16000, 1);

    // the first frame anchors the stream (counter 1)
    expect(rx.decodeFrame(_craft(
        senderId: initiator, timestamp: 1000, counter: 1, plaintext: pcm)),
        isNotNull);

    // counter 2 is lost on the wire: 3, 4, 5 park and wait
    expect(rx.decodeFrame(_craft(
        senderId: initiator, timestamp: 1000, counter: 3, plaintext: pcm)),
        isNull);
    expect(rx.decodeFrame(_craft(
        senderId: initiator, timestamp: 1000, counter: 4, plaintext: pcm)),
        isNull);
    expect(rx.decodeFrame(_craft(
        senderId: initiator, timestamp: 1000, counter: 5, plaintext: pcm)),
        isNull);

    // counter 6 fills the room: the gap is given up as lost
    expect(rx.decodeFrame(_craft(
            senderId: initiator, timestamp: 1000, counter: 6, plaintext: pcm)),
        isNotNull);

    // the room drains in order
    expect(rx.dequeueFrame(), isNotNull);
    expect(rx.dequeueFrame(), isNotNull);
    expect(rx.dequeueFrame(), isNotNull);
    expect(rx.dequeueFrame(), isNull);
  });

  test('PLC: a lost Opus frame is concealed before the arrived frame',
      () async {
    final txGateway = FakeOpusGateway(sampleRate: 16000, channels: 1);
    final rxGateway = FakeOpusGateway(sampleRate: 16000, channels: 1);
    final tx = _codec(localId: initiator,
        factory: ({required int sampleRate, required int channels}) => txGateway);
    expect(await tx.init(), isTrue);
    final pcm = _pcm(16000, 1);
    final payloads = <Uint8List>[];
    for (var i = 0; i < 6; ++i) {
      payloads.add(tx.encodeFrame(VoiceFrame(
        pcm: pcm, sampleRate: 16000, channels: 1,
        senderId: initiator, time: DateTime.now(),
      ))!);
    }

    final rx = _codec(localId: receiver,
        factory: ({required int sampleRate, required int channels}) => rxGateway);
    await rx.init();
    // counter 1 anchors the stream
    expect(rx.decodeFrame(payloads[0]), isNotNull);
    // counter 2 is lost: 3, 4, 5 park and wait
    expect(rx.decodeFrame(payloads[2]), isNull);
    expect(rx.decodeFrame(payloads[3]), isNull);
    expect(rx.decodeFrame(payloads[4]), isNull);
    // counter 6 fills the room: the gap (2) is concealed first
    final concealed = rx.decodeFrame(payloads[5]);
    expect(concealed, isNotNull);
    expect(rxGateway.concealCalls, 1);
    final concealedPcm = PayloadFormat.int16ToPcm(
        Int16List(320)..fillRange(0, 320, 0x2222));
    expect(concealed!.pcm, equals(concealedPcm));

    // then the arrived frame 3 and the parked 4, 5, 6 follow without gaps
    for (var i = 0; i < 4; ++i) {
      final frame = rx.dequeueFrame();
      expect(frame, isNotNull);
      expect(frame!.pcm, equals(pcm));
    }
    expect(rx.dequeueFrame(), isNull);
    expect(rxGateway.concealCalls, 1);
  });

  test('PLC: a long gap conceals at most 4 frames', () async {
    final txGateway = FakeOpusGateway(sampleRate: 16000, channels: 1);
    final rxGateway = FakeOpusGateway(sampleRate: 16000, channels: 1);
    final tx = _codec(localId: initiator,
        factory: ({required int sampleRate, required int channels}) => txGateway);
    expect(await tx.init(), isTrue);
    final pcm = _pcm(16000, 1);
    final payloads = <Uint8List>[];
    for (var i = 0; i < 10; ++i) {
      payloads.add(tx.encodeFrame(VoiceFrame(
        pcm: pcm, sampleRate: 16000, channels: 1,
        senderId: initiator, time: DateTime.now(),
      ))!);
    }

    final rx = _codec(localId: receiver,
        factory: ({required int sampleRate, required int channels}) => rxGateway);
    await rx.init();
    // counter 1 anchors; counters 2..6 are lost (gap = 5)
    expect(rx.decodeFrame(payloads[0]), isNotNull);
    expect(rx.decodeFrame(payloads[6]), isNull); // 7 parks
    expect(rx.decodeFrame(payloads[7]), isNull); // 8 parks
    expect(rx.decodeFrame(payloads[8]), isNull); // 9 parks
    // counter 10 fills the room: 4 concealed frames then frame 7
    expect(rx.decodeFrame(payloads[9]), isNotNull);
    expect(rxGateway.concealCalls, 4);
    var frames = 1; // first concealed frame already returned above
    while (rx.dequeueFrame() != null) {
      frames += 1;
    }
    // 4 concealed + 7, 8, 9, 10 = 8 frames
    expect(frames, 8);
    expect(rxGateway.concealCalls, 4);
  });

  test('GCM tag: any tampered byte drops the packet', () async {
    final rx = _codec(localId: receiver);
    await rx.init();
    final pcm = _pcm(16000, 1);

    final original = _craft(
        senderId: initiator, timestamp: 6000, counter: 1, plaintext: pcm);
    for (var index in [0, 5, 20, original.length - 1]) {
      final tampered = Uint8List.fromList(original);
      tampered[index] ^= 0xFF; // AAD / nonce / ciphertext / tag
      expect(rx.decodeFrame(tampered), isNull, reason: 'byte $index');
    }
  });

  test('Opus round-trip with an injected gateway (codec=\'O\')', () async {
    final gateway = FakeOpusGateway(toc: 0x00); // TOC: mono
    final tx = _codec(localId: initiator,
        factory: ({required sampleRate, required channels}) => gateway);
    expect(await tx.init(), isTrue);
    expect(tx.opusReady, isTrue);

    final pcm = _pcm(16000, 1);
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNotNull);
    expect(payload!.length, lessThanOrEqualTo(1024));
    expect(payload[1], PayloadFormat.codecOpus);

    final rx = _codec(localId: receiver,
        factory: ({required sampleRate, required channels}) => gateway);
    await rx.init();
    final frame = rx.decodeFrame(payload);
    expect(frame, isNotNull);
    expect(frame!.pcm, equals(pcm));
    expect(frame.sampleRate, 16000);
    expect(frame.channels, 1);
    expect(frame.senderId, initiator);
  });

  test('mono CELT packet (config >= 16, s=0) round-trips', () async {
    // native restricted-lowdelay => CELT: a 16kHz mono 20ms frame has
    // config 23, s=0, c=1 - the config index alone does NOT mean stereo
    final gateway = FakeOpusGateway(toc: 0xB9);
    final tx = _codec(localId: initiator,
        factory: ({required sampleRate, required channels}) => gateway);
    expect(await tx.init(), isTrue);

    final pcm = _pcm(16000, 1);
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: pcm, sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNotNull);

    final rx = _codec(localId: receiver,
        factory: ({required sampleRate, required channels}) => gateway);
    await rx.init();
    final frame = rx.decodeFrame(payload!);
    expect(frame, isNotNull); // s=0: mono, matches the AAD => keep
    expect(frame!.pcm, equals(pcm));
  });

  test('tocIsStereo reads the s bit of the TOC', () {
    expect(PayloadFormat.tocIsStereo(0x00), isFalse); // SILK NB mono
    expect(PayloadFormat.tocIsStereo(0xB9), isFalse); // CELT WB 20ms mono
    expect(PayloadFormat.tocIsStereo(0xBD), isTrue); // CELT WB 20ms stereo
    expect(PayloadFormat.tocIsStereo(0xA4), isTrue); // CELT WB 2.5ms stereo
  });

  test('AAD vs TOC mismatch (mono/stereo) is dropped', () async {
    // TOC: CELT WB 2.5ms with the s bit set (0xA4) - a stereo source,
    // while the AAD declares mono
    final gateway = FakeOpusGateway(toc: 0xA4);
    final tx = _codec(localId: initiator,
        factory: ({required sampleRate, required channels}) => gateway);
    await tx.init();
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: _pcm(16000, 1), sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNotNull);
    expect(payload![1], PayloadFormat.codecOpus); // AAD says mono...

    final rx = _codec(localId: receiver,
        factory: ({required sampleRate, required channels}) => gateway);
    await rx.init();
    expect(rx.decodeFrame(payload), isNull); // ...TOC says stereo => drop
  });

  test('oversized Opus output is refused (ciphertext <= 992)', () async {
    final gateway = FakeOpusGateway(oversized: true);
    final tx = _codec(localId: initiator,
        factory: ({required sampleRate, required channels}) => gateway);
    await tx.init();
    final payload = tx.encodeFrame(VoiceFrame(
      pcm: _pcm(16000, 1), sampleRate: 16000, channels: 1,
      senderId: initiator, time: DateTime.now(),
    ));
    expect(payload, isNull);
  });

  test('outbound counter strictly increases and never repeats', () async {
    final tx = _codec(localId: initiator);
    await tx.init();
    int? previous;
    for (var i = 0; i < 3; ++i) {
      final payload = tx.encodeFrame(VoiceFrame(
        pcm: _pcm(16000, 1), sampleRate: 16000, channels: 1,
        senderId: initiator, time: DateTime.now(),
      ))!;
      final view = ByteData.sublistView(payload, 4, 16);
      final counter = view.getUint32(8, Endian.big);
      expect(counter, greaterThan(previous ?? 0));
      previous = counter;
    }
  });
}
