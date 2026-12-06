import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/read_state.dart';

void main() {
  test('confirmed empty is a value; refresh and failure retain it', () {
    final read = ReadState<List<int>>();
    expect(read.phase, ReadPhase.unread);
    final first = read.begin('a');
    expect(read.phase, ReadPhase.initialLoading);
    expect(read.complete(first, []), isTrue);
    expect(read.phase, ReadPhase.ready);
    final refresh = read.begin('a');
    expect(read.phase, ReadPhase.refreshing);
    expect(read.value, isEmpty);
    expect(read.fail(refresh, StateError('network')), isTrue);
    expect(read.phase, ReadPhase.stale);
    expect(read.value, isEmpty);
  });
  test('identity and revision invalidate stale responses', () {
    final read = ReadState<int>();
    read.complete(read.begin('a'), 3);
    final old = read.begin('a');
    final next = read.begin('b');
    expect(read.value, isNull);
    expect(read.complete(old, 9), isFalse);
    expect(read.complete(next, 4, partial: true), isTrue);
    expect(read.phase, ReadPhase.partial);
    final pending = read.begin('b');
    read.reset();
    expect(read.fail(pending, StateError('late')), isFalse);
    expect(read.phase, ReadPhase.unread);
  });
  test('cold failure cannot become confirmed empty', () {
    final read = ReadState<int>();
    read.fail(read.begin('a'), StateError('offline'));
    expect(read.phase, ReadPhase.failed);
    expect(read.confirmed, isFalse);
  });
}
