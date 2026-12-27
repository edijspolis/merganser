import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';

import 'lab.dart';

/// Badges on signed commits.
void main() {
  setUpAll(wake);

  /// Stands in for gpg: says what the signature asks for.
  Future<void> gpg(Lab lab, {String missing = 'say ERRSIG B5690EEEBB952194 1 10 00 1700000000 9; exit 2'}) async {
    final file = File('${lab.folder.path}/gpg')
      ..writeAsStringSync('''
#!/bin/sh
for a; do test -f "\$a" && sig=\$a; done
cat >/dev/null
say() { echo "[GNUPG:] \$*"; }
who='0123456789ABCDEF Mara Lindqvist <mara@example.com>'
say NEWSIG
case \$(cat "\$sig") in
*good*) say GOODSIG \$who; say TRUST_ULTIMATE 0 pgp;;
*stranger*) say GOODSIG \$who; say TRUST_UNDEFINED 0 pgp;;
*old*) say EXPKEYSIG \$who;;
*revoked*) say REVKEYSIG \$who;;
*bad*) say BADSIG \$who; exit 1;;
*) $missing;;
esac
''');
    await lab.t.runAsync(() => Process.run('chmod', ['+x', file.path]));
    await lab.git(['config', 'gpg.program', file.path]);
  }

  /// Puts commits with such signatures on top, the last one newest.
  Future<void> sign(Lab lab, List<String> words) async {
    for (final w in words) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000, who = 'Mara Lindqvist <mara@example.com> $now +0000';
      final tree = await lab.git(['rev-parse', 'HEAD^{tree}']), up = await lab.git(['rev-parse', 'HEAD']);
      await lab.write('.git/crafted', 'tree $tree\nparent $up\nauthor $who\ncommitter $who\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n $w\n -----END PGP SIGNATURE-----\n\nThe $w one\n');
      await lab.git([
        'reset',
        '--quiet',
        '--soft',
        await lab.git(['hash-object', '-t', 'commit', '-w', '.git/crafted']),
      ]);
    }
    await lab.refresh();
  }

  testWidgets('says of every signed commit whether that holds', (t) async {
    final lab = await Lab.open(t);
    expect(find.bySemanticsLabel(RegExp('Signed|Verified')), findsNothing);
    await gpg(lab);
    await sign(lab, ['old', 'revoked', 'stranger', 'missing', 'bad', 'good']);
    await lab.until(() => lab.desk.signs.length == 6, 'the signatures to be checked');
    await lab.rest();
    for (final (word, says) in [
      ('good', 'Verified'),
      ('bad', 'Bad signature'),
      ('missing', 'Signed, not checked'),
      ('stranger', 'Signed, key not trusted'),
      ('revoked', 'Signed with a revoked key'),
      ('old', 'Signed, key expired'),
    ]) {
      final row = find.bySemanticsLabel(RegExp('^The $word one, .*, $says'));
      expect(row, findsOneWidget);
      await lab.tap(row);
      await lab.until(() => find.bySemanticsLabel(says).evaluate().isNotEmpty, '"$says" on the commit as well');
      expect(find.bySemanticsLabel(says), findsOneWidget);
    }
    await lab.shot('signs-old');
    await lab.tap(find.bySemanticsLabel(RegExp('^The bad one')));
    await lab.shot('signs');
    await lab.tap(find.bySemanticsLabel('Bad signature'));
    expect(find.textContaining('changed after it was signed'), findsOneWidget);
    await lab.shot('sign-bad');
    await lab.tap('Close');
    await lab.tap(find.bySemanticsLabel(RegExp('^The good one')));
    await lab.tap(find.bySemanticsLabel('Verified'));
    expect(find.textContaining('Signed by Mara Lindqvist <mara@example.com>.'), findsOneWidget);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    await lab.tap('Copy the key\'s name');
    expect(copied, '0123456789ABCDEF');
    // the others have none
    await lab.tap(find.bySemanticsLabel(RegExp('^Warn crews 40')));
    expect(find.bySemanticsLabel(RegExp('^(Signed|Verified)')), findsNothing);
    await lab.close();
  });

  testWidgets('checks again once you have the key', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await gpg(lab);
    await sign(lab, ['missing', 'missing', 'missing']);
    await lab.until(() => lab.desk.signs.length == 3, 'the signatures to be checked');
    final rows = find.bySemanticsLabel(RegExp('^The missing one'));
    await lab.tap(rows.at(1));
    await lab.shot('signs-small');
    await lab.tap(find.bySemanticsLabel('Signed, not checked'));
    expect(find.textContaining('github.com/web-flow.gpg'), findsOneWidget);
    await lab.shot('sign-github');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await gpg(lab, missing: 'say GOODSIG B5690EEEBB952194 GitHub; say TRUST_FULLY 0 pgp');
    await lab.tap(rows.at(2));
    await lab.until(() => lab.desk.signs.length == 3 && lab.desk.signs.values.every((s) => s.state == SignState.good), 'all of them to be checked again');
    await lab.rest();
    expect(find.bySemanticsLabel(RegExp('^The missing one, .*, Verified')), findsNWidgets(3));
    await lab.close();
  });
}
