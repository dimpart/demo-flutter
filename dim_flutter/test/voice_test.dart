import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dim_flutter/src/dim_vomp.dart';

void main() {
  const frameBytes = 640; // 16kHz * 20ms * mono * s16le

  test('MicRecorder slices chunks into exact 20ms frames (event-driven)',
      () async {
    final controller = StreamController<Uint8List>(sync: true);
    final recorder =
        MicRecorder(capture: (rate, ch) => Future.value(controller.stream));
    final got = <int>[];
    recorder.onFrame = (pcm) => got.add(pcm.length);

    expect(await recorder.start(), isTrue);
    controller.add(Uint8List(frameBytes * 3 + 320));
    expect(got, [frameBytes, frameBytes, frameBytes],
        reason: 'frames are emitted the moment they are complete');
    // the remaining half frame becomes a full frame as soon as it is fed
    controller.add(Uint8List(320));
    expect(got.length, 4, reason: 'half frame + half frame = one frame');

    await recorder.stop();
    await controller.close();
  });

  test('PcmSpeaker pre-buffers, then drains one frame per 20ms tick',
      () async {
    final played = <int>[];
    final player = PcmSpeaker(output: (pcm) => played.add(pcm.length));

    expect(await player.start(), isTrue);
    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes));
    await Future.delayed(const Duration(milliseconds: 25));
    expect(played, isEmpty, reason: 'nothing may play before the threshold');
    expect(player.backlog, 2);

    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes));
    player.push(Uint8List(frameBytes)); // threshold reached: 8 queued
    await Future.delayed(const Duration(milliseconds: 150));
    expect(played, List.filled(7, frameBytes),
        reason: 'one frame per 20ms tick after pre-buffering');
    expect(player.backlog, 1);

    await player.stop();
  });
}
