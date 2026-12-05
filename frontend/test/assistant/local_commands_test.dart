import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/local_commands.dart';

void main() {
  group('matchLocalCommand', () {
    test('the four commands, as said or typed', () {
      expect(matchLocalCommand('pause'), LocalCommand.pause);
      expect(matchLocalCommand('next'), LocalCommand.next);
      expect(matchLocalCommand('previous'), LocalCommand.previous);
      expect(matchLocalCommand('shuffle'), LocalCommand.shuffle);
    });

    test('ignores case, spaces and punctuation', () {
      expect(matchLocalCommand('  Pause. '), LocalCommand.pause);
      expect(matchLocalCommand('NEXT!'), LocalCommand.next);
      expect(matchLocalCommand('Previous?'), LocalCommand.previous);
      expect(matchLocalCommand('shuffle,'), LocalCommand.shuffle);
    });

    test('a few plain ways of saying the same thing', () {
      expect(matchLocalCommand('pause the music'), LocalCommand.pause);
      expect(matchLocalCommand('next song'), LocalCommand.next);
      expect(matchLocalCommand('skip'), LocalCommand.next);
      expect(matchLocalCommand('previous track'), LocalCommand.previous);
      expect(matchLocalCommand('go back'), LocalCommand.previous);
      expect(matchLocalCommand('shuffle my music'), LocalCommand.shuffle);
    });

    test('anything longer is the assistant\'s to answer, not a command', () {
      expect(
        matchLocalCommand('pause for a second and tell me a joke'),
        isNull,
      );
      expect(matchLocalCommand('play the next song by Queen'), isNull);
      expect(matchLocalCommand('next week'), isNull);
      expect(matchLocalCommand('shuffle my rock playlist'), isNull);
      expect(matchLocalCommand(''), isNull);
      expect(matchLocalCommand('   '), isNull);
    });
  });

  group('LocalCommand', () {
    test('becomes the same action the server would send', () {
      final pause = LocalCommand.pause.toAction('local-1') as ControlAction;
      expect(pause.actionId, 'local-1');
      expect(pause.kind, ControlKind.pause);
      expect(
        (LocalCommand.next.toAction('x') as ControlAction).kind,
        ControlKind.next,
      );
      expect(
        (LocalCommand.previous.toAction('x') as ControlAction).kind,
        ControlKind.previous,
      );
      expect(
        (LocalCommand.shuffle.toAction('x') as ControlAction).kind,
        ControlKind.shuffleOn,
      );
    });
  });
}
