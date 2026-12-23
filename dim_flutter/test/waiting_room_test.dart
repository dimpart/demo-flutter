import 'package:flutter_test/flutter_test.dart';

import 'package:dim_flutter/src/vomp/payload/waiting_room.dart';

void main() {
  test('the first passenger anchors the stream and departs when due', () {
    final room = WaitingRoom<String>();
    expect(room.isEmpty, isTrue);
    expect(room.due, isFalse);

    expect(room.park(5, 'a'), isTrue); // anchors the stream: next = 5
    expect(room.next, 5);
    expect(room.due, isTrue);

    expect(room.pop(), 'a');
    expect(room.next, 6);
    expect(room.isEmpty, isTrue);
    expect(room.due, isFalse);
  });

  test('stale passengers and duplicate slots are refused', () {
    final room = WaitingRoom<String>();
    room.park(5, 'a');
    room.pop(); // next = 6

    expect(room.park(5, 'stale'), isFalse); // below the cursor
    expect(room.park(6, 'due'), isTrue);
    expect(room.park(6, 'dup'), isFalse); // slot taken
    expect(room.length, 1);
    expect(room.pop(), 'due');
  });

  test('a passenger too far ahead of the cursor is refused', () {
    final room = WaitingRoom<String>(window: 64);
    room.park(5, 'a');
    room.pop(); // next = 6

    expect(room.park(6 + 64, 'far'), isFalse); // beyond the window
    expect(room.park(6, 'near'), isTrue);      // the exact next is fine
  });

  test('a gap holds the room back until it is full', () {
    final room = WaitingRoom<String>(capacity: 2);
    room.park(10, 'a');
    expect(room.pop(), 'a'); // next = 11

    room.park(13, 'c'); // 11 is lost: 13 parks and waits
    expect(room.due, isFalse);
    expect(room.full, isFalse);

    room.park(12, 'b'); // the room fills: full => the gap (11) is skipped
    expect(room.full, isTrue);
    expect(room.due, isFalse); // 12 is still ahead of the cursor
    expect(room.pop(), 'b');   // the caller pops: the cursor skips 11
    expect(room.next, 13);
    expect(room.due, isTrue);
    expect(room.pop(), 'c');
    expect(room.next, 14);
  });

  test('full: the gap is given up as lost, the room departs anyway', () {
    final room = WaitingRoom<String>(capacity: 2);
    room.park(10, 'a');
    expect(room.pop(), 'a'); // next = 11

    room.park(12, 'b'); // 11 is lost: 12 parks ahead of the gap
    expect(room.due, isFalse);

    room.park(13, 'c'); // room full => the gap is given up as lost
    expect(room.full, isTrue);
    expect(room.pop(), 'b'); // 12 departs, the cursor skips 11
    expect(room.next, 13);
    expect(room.due, isTrue);
    expect(room.pop(), 'c');
    expect(room.next, 14);
  });

  test('clear: back to the unsynced state, the stream re-anchors', () {
    final room = WaitingRoom<String>();
    room.park(5, 'a');
    room.pop();

    room.park(7, 'b'); // ahead of the cursor (next = 6)
    room.clear();
    expect(room.isEmpty, isTrue);
    expect(room.next, 0);
    expect(room.due, isFalse);

    expect(room.park(2, 'c'), isTrue); // re-anchors from any counter
    expect(room.next, 2);
    expect(room.due, isTrue);
    expect(room.pop(), 'c');
  });

  test('loss: clean departures keep the rate at zero', () {
    final room = WaitingRoom<String>();
    for (int c = 5; c < 15; c++) {
      room.park(c, 'x');
      expect(room.pop(), 'x');
      expect(room.lossRate, 0.0); // optimistic startup: no scary numbers
    }
  });

  test('loss: a skipped counter is given up at pop', () {
    final room = WaitingRoom<String>();
    room.park(10, 'a');
    expect(room.pop(), 'a'); // next = 11

    room.park(12, 'b'); // 11 is lost
    expect(room.pop(), 'b');
    expect(room.lossRate, closeTo(0.01, 1e-12)); // 1 of the 100 slots

    room.park(13, 'c');
    expect(room.pop(), 'c');
    expect(room.lossRate, closeTo(0.01, 1e-12)); // stays until it slides out
  });

  test('lastGap: reports the counters given up by the last pop', () {
    final room = WaitingRoom<String>();
    room.park(10, 'a');
    expect(room.pop(), 'a');
    expect(room.lastGap, 0); // first passenger anchors the stream

    room.park(12, 'b'); // 11 is lost
    expect(room.pop(), 'b');
    expect(room.lastGap, 1);

    room.park(16, 'c'); // 13, 14, 15 are lost
    expect(room.pop(), 'c');
    expect(room.lastGap, 3);

    room.park(17, 'd');
    expect(room.pop(), 'd');
    expect(room.lastGap, 0);

    room.clear();
    expect(room.lastGap, 0);
  });

  test('loss: the ring is exact once 100 counters have passed', () {
    final room = WaitingRoom<String>();
    room.park(10, 'a');
    room.pop();
    room.park(12, 'b'); // 11 is lost
    room.pop();
    for (int c = 13; c <= 109; c++) { // fill the window: 100 counters seen
      room.park(c, 'x');
      room.pop();
    }
    expect(room.lossRate, closeTo(0.01, 1e-12));

    for (int c = 110; c <= 209; c++) { // the old loss slides out entirely
      room.park(c, 'x');
      room.pop();
    }
    expect(room.lossRate, 0.0);
  });

  test('loss: clear resets the ring for a re-anchored stream', () {
    final room = WaitingRoom<String>();
    room.park(10, 'a');
    room.pop();
    room.park(12, 'b'); // 11 is lost
    room.pop();
    expect(room.lossRate, closeTo(0.01, 1e-12));

    room.clear();
    expect(room.lossRate, 0.0);

    room.park(500, 'c'); // re-anchors from any counter, meter is fresh
    expect(room.pop(), 'c');
    expect(room.lossRate, 0.0);
  });
}
