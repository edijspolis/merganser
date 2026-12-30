import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/tap.dart';

import 'lab.dart';

/// Presses whatever there is, in any order, while other people work on the same files. Afterwards the app and git
/// have to agree, and nothing may have gone wrong on the way. More of it with
/// `MONKEYS=1-20 STEPS=100 flutter test test/monkey_test.dart`.
void main() {
  setUpAll(wake);

  final (first, last) = switch ((Platform.environment['MONKEYS'] ?? '1-2').split('-').map(int.parse).toList()) {
    [final a] => (a, a),
    [final a, final b, ...] => (a, b),
    _ => (1, 1),
  };
  final steps = int.parse(Platform.environment['STEPS'] ?? '40');

  for (var seed = first; seed <= last; seed++) {
    testWidgets('monkey $seed', (t) async {
      final dice = Random(seed), lab = await Lab.open(t, size: seed.isEven ? const Size(1440, 900) : const Size(1000, 700));
      final did = <String>[];

      Future<void> press() async {
        final all = find.byType(Tap).hitTestable().evaluate().toList();
        if (all.isEmpty) return;
        final one = all[dice.nextInt(all.length)], tap = one.widget as Tap;
        if (tap.onTap == null) return;
        final says = tap.label ?? find.descendant(of: find.byWidget(tap), matching: find.byType(RichText)).evaluate().map((e) => (e.widget as RichText).text.toPlainText()).join(' ');
        final right = tap.onRightTap != null && dice.nextInt(3) == 0;
        did.add('${right ? 'right-click' : 'press'} "$says"');
        await t.tapAt(t.getCenter(find.byWidget(tap).hitTestable().first), buttons: right ? kSecondaryButton : kPrimaryButton);
      }

      Future<void> key() async {
        const plain = [
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.pageDown,
          LogicalKeyboardKey.home,
          LogicalKeyboardKey.end,
          LogicalKeyboardKey.escape,
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.tab,
          LogicalKeyboardKey.f5,
        ];
        const held = [
          LogicalKeyboardKey.digit1,
          LogicalKeyboardKey.digit2,
          LogicalKeyboardKey.digit3,
          LogicalKeyboardKey.digit0,
          LogicalKeyboardKey.keyK,
          LogicalKeyboardKey.keyF,
          LogicalKeyboardKey.enter,
        ];
        final ctrl = dice.nextBool(), k = ctrl ? held[dice.nextInt(held.length)] : plain[dice.nextInt(plain.length)];
        did.add('key ${ctrl ? 'Ctrl+' : ''}${k.keyLabel}');
        // Flutter's own checks don't allow Escape for a window that was never drawn
        await t.pump();
        if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(k);
        if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }

      Future<void> type() async {
        final fields = find.byType(EditableText).hitTestable().evaluate().toList();
        if (fields.isEmpty) return;
        final text = const ['moon', 'A change', 'gust-lines', '', 'ÄÖ 🦆'][dice.nextInt(5)];
        did.add('type "$text"');
        await t.enterText(find.byWidget(fields[dice.nextInt(fields.length)].widget), text);
      }

      Future<void> meddle() async {
        final repo = lab.shell.desk?.path;
        if (repo == null || !Directory(repo).existsSync()) return;
        Future<void> git(List<String> args) => t.runAsync(() => Process.run('git', args, workingDirectory: repo));
        switch (dice.nextInt(10)) {
          case 0:
            did.add('someone edits a file');
            final f = File('$repo/src/units.ts');
            if (f.existsSync()) f.writeAsStringSync('${f.readAsStringSync()}// ${dice.nextInt(99)}\n');
          case 1:
            did.add('someone adds a file');
            File('$repo/new ${dice.nextInt(9)}.txt').writeAsStringSync('hello\n' * dice.nextInt(5));
          case 2:
            did.add('someone deletes a file');
            final f = File('$repo/README.md');
            if (f.existsSync()) f.deleteSync();
          case 3:
            did.add('someone commits');
            await git(['commit', '--quiet', '-am', 'From outside ${dice.nextInt(99)}']);
          case 4:
            did.add('someone switches');
            await git([
              'checkout',
              '--quiet',
              const ['main', 'offline-tables', 'storm-alerts'][dice.nextInt(3)],
            ]);
          case 5:
            did.add('someone stages everything');
            await git(['add', '-A']);
          case 6:
            did.add('someone merges');
            await git([
              'merge',
              '--quiet',
              const ['main', 'offline-tables', 'storm-alerts'][dice.nextInt(3)],
            ]);
          case 7:
            did.add('someone gives up');
            await git([
              const ['merge', 'rebase', 'cherry-pick', 'revert'][dice.nextInt(4)],
              '--abort',
            ]);
          case 8:
            did.add('someone stashes');
            await git(['stash', dice.nextBool() ? 'push' : 'pop', '--quiet']);
          case 9:
            did.add('someone rebases');
            await git(['stash', '--quiet']);
            await git(['rebase', '--quiet', 'main']);
        }
        if (dice.nextBool()) lab.shell.desk?.refresh();
      }

      // some start in the middle of things
      if (seed % 3 == 0) {
        lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'main'));
        await lab.rest();
      }

      Object? wrong;
      for (var i = 0; i < steps && wrong == null; i++) {
        switch (dice.nextInt(10)) {
          case 0:
            await meddle();
          case 1 || 2:
            await key();
          case 3:
            await type();
          default:
            await press();
        }
        // sometimes everything happens at once
        if (dice.nextInt(4) > 0) await lab.rest();
        wrong = t.takeException();
      }
      printOnFailure(did.join('\n'));
      expect(wrong, null, reason: did.reversed.take(6).toList().reversed.join(' > '));
      await lab.rest();

      final desk = lab.shell.desk;
      if (desk != null) {
        await t.runAsync(desk.refresh);
        await lab.rest();
        expect(t.takeException(), null);
        final repo = desk.path;
        expect(desk.state.head, await lab.git(['rev-parse', 'HEAD'], at: repo));
        expect(desk.state.branch ?? '', await lab.git(['branch', '--show-current'], at: repo));
        final status = (await lab.git(['status', '--porcelain', '--untracked-files=all', '-z'], at: repo)).split('\x00').where((l) => l.isNotEmpty).length;
        if (!desk.merging) expect(desk.changes!.length + desk.changes!.where((c) => c.file.oldPath != null).length, status);
        expect(
          desk.merging,
          File('$repo/.git/MERGE_HEAD').existsSync() ||
              File('$repo/.git/CHERRY_PICK_HEAD').existsSync() ||
              File('$repo/.git/REVERT_HEAD').existsSync() ||
              Directory('$repo/.git/rebase-merge').existsSync() ||
              desk.clashes.isNotEmpty,
        );
        await lab.git(['fsck', '--no-dangling'], at: repo);
        expect(File('$repo/.git/index.lock').existsSync(), false);
      }
      await lab.close();
    });
  }
}
