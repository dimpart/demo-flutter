/* license: https://mit-license.org
 *
 *  Magpie Bridge
 *
 *                               Written in 2026 by Moky <albert.moky@gmail.com>
 *
 * ==============================================================================
 * The MIT License (MIT)
 *
 * Copyright (c) 2026 Albert Moky
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 * ==============================================================================
 */
import 'dart:collection';
import 'dart:typed_data';

/// A tiny ordered waiting room for packets that arrive ahead of their
/// turn: passengers park here sorted by their counter, and depart in
/// strictly increasing order once the cursor (`next`) reaches them.
///
/// The cursor starts at 0 ("unsynced"): the very first passenger anchors
/// it, so the stream may begin at any counter. Late passengers (counter
/// below the cursor) and duplicates are rejected on arrival - the caller
/// decides how to account for them. Passengers too far ahead of the
/// cursor (beyond [window]) are refused too, so a stray spoofed packet
/// cannot push the cursor away from the stream.
///
/// - `due`: the first passenger's counter matches the cursor - it can
///   depart right now;
/// - `full`: the room holds [capacity] passengers - the gap in front of
///   them must be given up as lost, serve the first anyway.
///
/// ```dart
/// room.park(counter, payload);
/// if (room.due || room.full) {
///     final payload = room.pop(); // the cursor advances past it
/// }
/// ```
class WaitingRoom<T> {
  WaitingRoom({this.capacity = 8, this.window = 64});

  /// How many passengers the room may hold before the gaps in front of
  /// them are given up as lost.
  final int capacity;

  /// How far ahead of the cursor a passenger may park (in counters):
  /// anything beyond is refused, keeping spoofed packets from dragging
  /// the cursor away from the stream.
  final int window;

  final SplayTreeMap<int, T> _slots = SplayTreeMap<int, T>();

  /// Loss statistics over the inbound counter sequence, fed by [pop].
  final _LossMeter _loss = _LossMeter();

  /// The counter expected to depart next; 0 = unsynced (no passenger
  /// seen yet). Monotonic within the stream, advanced by [pop].
  int get next => _next;
  int _next = 0;

  /// How many counters in front of the last popped passenger were given
  /// up as lost (0 when the departure was contiguous).
  int get lastGap => _lastGap;
  int _lastGap = 0;

  /// Whether the room holds no passenger at all.
  bool get isEmpty => _slots.isEmpty;

  /// How many passengers are waiting.
  int get length => _slots.length;

  /// Whether the first passenger is due for departure (its counter
  /// matches the cursor). Always false when the room is empty.
  bool get due {
    final first = _slots.isEmpty ? null : _slots.firstKey();
    return first != null && first <= _next;
  }

  /// Whether the room is at capacity (a gap in front of the passengers
  /// must be given up as lost, serve the first anyway).
  bool get full => _slots.length >= capacity;

  /// Recent loss rate in [0..1] over the last 100 counters of the
  /// stream (see [_LossMeter] for the startup semantics).
  double get lossRate => _loss.lossRate;

  /// Park a passenger for its turn. Returns false when the passenger is
  /// stale (counter below the cursor), a duplicate (the slot is taken),
  /// or too far ahead of the cursor (beyond [window]).
  bool park(int counter, T value) {
    if (_next == 0) {
      _next = counter; // the first passenger anchors the stream
    }
    if (counter < _next || counter >= _next + window) {
      return false;
    }
    if (_slots.containsKey(counter)) {
      return false; // duplicate
    }
    _slots[counter] = value;
    return true;
  }

  /// Remove the first passenger from the room and advance the cursor
  /// past it (the gap in front is exposed by [lastGap]).
  /// The room must not be empty.
  T pop() {
    final counter = _slots.firstKey()!;
    _lastGap = counter > _next ? counter - _next : 0;
    _loss.onPop(counter, _next);
    final T value = _slots.remove(counter) as T;
    _next = counter + 1;
    return value;
  }

  /// Drop every passenger and reset the cursor to the unsynced state:
  /// the next passenger re-anchors the stream.
  void clear() {
    _slots.clear();
    _next = 0;
    _lastGap = 0;
    _loss.reset();
  }
}

/// Sliding loss meter over a ring of 100 counters: the room feeds it at
/// every [WaitingRoom.pop] - the arrival itself plus the gap given up
/// in front of the cursor - and callers read the recent rate.
///
/// Optimistic startup: unseen counters default to arrived, so the ring
/// shows a mild rate while the stream is young (the first real losses
/// show up diluted); it is exact once 100 counters have been processed.
/// Ticks happen strictly in counter order (pop is in-order and a late
/// passenger never reaches pop), so each slot always reflects the one
/// counter of the current window it stands for.
class _LossMeter {
  static const int window = 100;

  final Uint8List _ring = Uint8List(window)..fillRange(0, window, 1);

  /// count of 1s currently held in the ring
  int _arrived = window;

  /// recent loss rate in [0..1] over the last [window] counters
  double get lossRate => (window - _arrived) / window;

  /// The room popped [counter] while its cursor stood at [expected]:
  /// every skipped counter in front is given up as lost.
  void onPop(int counter, int expected) {
    for (int g = expected; g < counter; g++) {
      _set(g, 0);
    }
    _set(counter, 1);
  }

  /// back to the optimistic all-arrived state (re-anchoring)
  void reset() {
    _ring.fillRange(0, window, 1);
    _arrived = window;
  }

  void _set(int counter, int value) {
    final idx = counter % window;
    if (_ring[idx] != value) {
      _ring[idx] = value;
      _arrived += value == 1 ? 1 : -1;
    }
  }
}
