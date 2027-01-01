import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/claude.dart';
import 'package:merganser/screens/turns.dart';

import 'lab.dart';

/// What each request to Claude Code changed.
void main() {
  setUpAll(wake);

  final program = '${Directory.current.path}/engine/target/release/merganser-server';

  group('the settings of Claude', () {
    late Directory at;
    late Claude claude;
    File file() => File('${at.path}/settings.json');
    dynamic read() => jsonDecode(file().readAsStringSync());
    setUp(() {
      at = Directory.systemTemp.createTempSync('merganser');
      claude = Claude(program: program, folder: at.path);
    });
    tearDown(() => at.deleteSync(recursive: true));

    test('get two entries, and lose only those', () async {
      await claude.look();
      expect((claude.able, claude.on), (true, false));
      expect(await claude.set(true), isNull);
      expect(claude.on, isTrue);
      expect(read()['hooks'].keys, ['UserPromptSubmit', 'Stop']);
      expect(await claude.set(false), isNull);
      expect(claude.on, isFalse);
      expect(read(), <String, dynamic>{});
    });

    test('keep everything else', () async {
      const mine = {
        'model': 'opus',
        'hooks': {
          'Stop': [
            {
              'matcher': '',
              'hooks': [
                {'type': 'command', 'command': 'notify-send done'},
              ],
            },
          ],
          'PreToolUse': [
            {'matcher': 'Bash', 'hooks': <dynamic>[]},
          ],
        },
        'permissions': {
          'allow': ['Bash(ls)'],
        },
      };
      // some keep the real file elsewhere
      final real = File('${at.path}/real.json')..writeAsStringSync(jsonEncode(mine));
      Process.runSync('chmod', ['600', real.path]);
      Link(file().path).createSync(real.path);
      expect(await claude.set(true), isNull);
      expect(await claude.set(true), isNull);
      expect((read()['hooks']['Stop'] as List).length, 2, reason: 'not once more each time');
      expect(read()['permissions'], mine['permissions']);
      expect(FileSystemEntity.isLinkSync(file().path), isTrue);
      expect(real.statSync().modeString(), 'rw-------');
      // another Merganser takes the place of the old one
      final other = Claude(program: '/gone/it\'s here/merganser-server', folder: at.path);
      await other.look();
      expect(other.on, isFalse);
      expect(await other.set(true), isNull);
      expect((read()['hooks']['Stop'] as List).length, 2);
      final command = read()['hooks']['Stop'][1]['hooks'][0]['command'] as String;
      final ran = Process.runSync('sh', ['-c', command]);
      expect((ran.exitCode, ran.stdout, ran.stderr), (0, '', ''), reason: 'a program that is gone says nothing');
      expect(await claude.set(false), isNull);
      expect(read(), mine);
    });

    test('stay as they are when they make no sense', () async {
      for (final text in ['{ // mine\n}', '[]', '{"hooks": 3}', '{"hooks": {"Stop": "x"}}']) {
        file().writeAsStringSync(text);
        expect(await claude.set(true), contains('Nothing was changed'));
        expect(file().readAsStringSync(), text);
      }
      expect((Claude(program: program, folder: '${at.path}/none')..look()).able, isFalse);
    });
  });

  /// Does what Claude Code does, by what is in its settings.
  Future<void> tell(Lab lab, String event, [String prompt = '']) async {
    final set = jsonDecode(File('${lab.folder.path}/claude/settings.json').readAsStringSync());
    final command = set['hooks'][event][0]['hooks'][0]['command'] as String;
    final said = File('${lab.folder.path}/said')..writeAsStringSync(jsonEncode({'hook_event_name': event, 'session_id': 's', 'cwd': lab.repo, 'prompt': prompt}));
    final ran = await lab.t.runAsync(() => Process.run('sh', ['-c', '{ $command; } < "\$0"', said.path]));
    expect((ran!.exitCode, '${ran.stdout}${ran.stderr}'), (0, ''));
  }

  Future<void> find_(Lab lab) async {
    await lab.ctrl(LogicalKeyboardKey.keyK);
    await lab.t.enterText(find.byType(EditableText).last, 'request to claude');
    await lab.rest();
    await lab.t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
  }

  testWidgets('shows what each request changed, and undoes one', (t) async {
    final lab = await Lab.open(t);
    Directory('${lab.folder.path}/claude').createSync();
    await find_(lab);
    await lab.until(() => find.text('Switch it on').evaluate().isNotEmpty, 'the offer');
    await lab.shot('turns-off');
    await lab.tap('Switch it on');
    await lab.until(() => find.textContaining('Nothing yet').evaluate().isNotEmpty, 'the switch');
    await lab.shot('turns-none');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();

    await lab.tap(find.textContaining('Changes'));
    expect(find.byType(TurnsBar), findsNothing);
    final before = lab.desk.changes!.length;
    await tell(lab, 'UserPromptSubmit', 'Limit the tries\nFive are enough, and say so in the log');
    await lab.write('src/tries.ts', 'export const tries = 5;\n');
    await lab.write('src/log.ts', 'export const log = [];\n');
    await lab.refresh();
    await lab.until(() => lab.desk.turns.length == 1, 'the request');
    await lab.rest();
    expect(find.textContaining('Not done yet'), findsOneWidget);
    await tell(lab, 'Stop');
    await tell(lab, 'UserPromptSubmit', 'Make it three');
    await lab.write('src/tries.ts', 'export const tries = 3;\n');
    await lab.write('src/third.ts', 'export {};\n');
    await tell(lab, 'Stop');
    await lab.refresh();
    await lab.until(() => lab.desk.turns.length == 2 && lab.desk.turns.first.done != null, 'both requests');
    await lab.rest();
    expect(find.text('Claude, 2 files, just now'), findsOneWidget);
    await lab.shot('turns-bar');

    await lab.tap('All 2');
    await lab.shot('turns-list');
    await lab.tap('Limit the tries');
    await lab.until(() => find.textContaining('src/tries.ts was changed again later').evaluate().isNotEmpty, 'the request');
    await lab.rest();
    await lab.shot('turns-clash');
    expect(find.text('Undo this request'), findsNothing);
    await lab.tap('All requests');
    await lab.tap(find.text('Make it three').last);
    await lab.until(() => find.textContaining('export').evaluate().isNotEmpty || find.textContaining('export', findRichText: true).evaluate().isNotEmpty, 'the lines');
    await lab.rest();
    await lab.shot('turns-one');
    await lab.tap('Undo this request');
    await lab.until(() => lab.shell.message?.text.startsWith('Undid "Make it three" in 2 files') ?? false, 'the undo');
    await lab.rest();
    await lab.shot('turns-undone');
    expect((lab.read('src/tries.ts'), lab.exists('src/third.ts'), lab.exists('src/log.ts')), ('export const tries = 5;\n', false, true));
    expect(lab.desk.changes!.length, before + 2);

    // now the first one can go as well, and both can come back
    await lab.tap('All 2');
    await lab.tap(find.text('Make it three').last);
    await lab.until(() => find.textContaining('None of it is left').evaluate().isNotEmpty, 'the empty request');
    await lab.tap('All requests');
    await lab.tap('Limit the tries');
    await lab.until(() => find.textContaining('export', findRichText: true).evaluate().isNotEmpty, 'the lines');
    await lab.rest();
    await lab.tap('Undo this request');
    await lab.until(() => !lab.exists('src/log.ts'), 'the second undo');
    await lab.rest();
    expect(lab.desk.changes!.length, before);
    await lab.tap('Undo');
    await lab.until(() => lab.exists('src/log.ts'), 'the way back');
    await lab.rest();
    await lab.close();
  }, skip: far);

  testWidgets('fits into a small window, and is off again in Settings', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    Directory('${lab.folder.path}/claude').createSync();
    await t.runAsync(() => lab.shell.claude.set(true));
    await tell(lab, 'UserPromptSubmit', 'A very long request that goes on and on, and says everything there is to say about it in a single line without an end');
    await lab.write('src/a.ts', 'export {};\n');
    await tell(lab, 'Stop');
    await lab.tap(find.textContaining('Changes'));
    await lab.refresh();
    await lab.until(() => lab.desk.turns.length == 1, 'the request');
    await lab.rest();
    await lab.shot('turns-small');
    await lab.tap('Look');
    await lab.tap(find.textContaining('A very long request').last);
    await lab.until(() => find.textContaining('export', findRichText: true).evaluate().isNotEmpty, 'the lines');
    await lab.rest();
    await lab.shot('turns-small-one');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.ctrl(LogicalKeyboardKey.comma);
    await lab.until(() => find.text('Requests to Claude Code').evaluate().isNotEmpty, 'the setting');
    await t.ensureVisible(find.text('Requests to Claude Code'));
    await lab.rest();
    await lab.shot('turns-settings');
    await lab.tap(
      find.descendant(
        of: find.ancestor(of: find.text('Requests to Claude Code'), matching: find.byType(Column)).at(1),
        matching: find.text('Off'),
      ),
    );
    await lab.until(() => !lab.shell.claude.on, 'the switch');
    expect(File('${lab.folder.path}/claude/settings.json').readAsStringSync().trim(), '{}');
    await lab.close();
  }, skip: far);

  testWidgets('says that it is for this computer only', (t) async {
    final lab = await Lab.open(t);
    await find_(lab);
    expect(find.textContaining('This works for folders on this computer only'), findsOneWidget);
    await lab.close();
  }, skip: !far);
}
