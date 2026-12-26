import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import 'commit_sheet.dart';

/// What to call a signature. Without a state, nobody has checked it yet.
String signWord(SignState? s) => switch (s) {
  null => 'Signed',
  SignState.good => 'Verified',
  SignState.untrusted => 'Signed, key not trusted',
  SignState.expired => 'Signed, key expired',
  SignState.revoked => 'Signed with a revoked key',
  SignState.bad => 'Bad signature',
  SignState.unknown => 'Signed, not checked',
};

bool _wrong(SignState? s) => s == SignState.bad || s == SignState.revoked;

/// A small shield: with a tick when the signature holds, with a cross when it doesn't, and empty when nobody can say.
class SignMark extends StatelessWidget {
  const SignMark(this.state, {super.key, required this.onPaper, this.size = 17});
  final SignState? state;
  final bool onPaper;
  final double size;

  @override
  Widget build(BuildContext context) {
    final good = state == SignState.good, wrong = _wrong(state);
    return MarkIcon(
      good ? Mark.shieldTick : (wrong ? Mark.shieldCross : Mark.shield),
      size: size,
      width: 1.6,
      color: good
          ? (onPaper ? Ink.plus : Ink.plusOnWater)
          : wrong
          ? (onPaper ? Ink.minus : Ink.minusOnWater)
          : (onPaper ? Ink.dim : Ink.haze),
    );
  }
}

/// The signature of a commit in words. A click tells more.
class SignPill extends StatelessWidget {
  const SignPill({super.key, required this.shell, required this.kind, required this.sign});
  final Shell shell;
  final SignKind kind;
  final SignInfo? sign;

  @override
  Widget build(BuildContext context) {
    final word = signWord(sign?.state);
    return Tap(
      onTap: sign == null ? null : () => showPaper(context, label: word, width: 520, builder: (_) => _About(shell, kind, sign!)),
      label: word,
      tip: 'About this signature',
      color: _wrong(sign?.state) ? Ink.removed : Ink.soft,
      radius: 10,
      height: 32,
      padding: const EdgeInsets.only(left: 9, right: 12),
      center: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SignMark(sign?.state, onPaper: true, size: 16),
          const SizedBox(width: 7),
          Text(
            word,
            style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.ink),
          ),
        ],
      ),
    );
  }
}

class _About extends StatelessWidget {
  const _About(this.shell, this.kind, this.sign);
  final Shell shell;
  final SignKind kind;
  final SignInfo sign;

  /// The keys GitHub signs with when someone merges or edits on its website.
  static const _gitHub = ['B5690EEEBB952194', '4AEE18F83AFDEB23'];

  String get _says {
    final who = sign.signer.isEmpty ? 'someone' : sign.signer;
    return switch (sign.state) {
      SignState.good => 'Signed by $who. Nobody has changed the commit since, and you trust this key.',
      SignState.untrusted when kind == SignKind.ssh =>
        'Nobody has changed the commit since it was signed. But the key isn\'t on your list of people, so it could be anyone\'s. The list is the file in git\'s setting gpg.ssh.allowedSignersFile.',
      SignState.untrusted => 'Signed by $who, and nobody has changed the commit since. But you haven\'t told GPG that you trust this key, so someone else could have made it under that name.',
      SignState.expired => 'Signed by $who, and nobody has changed the commit since. The signature or its key has run out, which is normal for older commits.',
      SignState.revoked => 'Signed with a key of $who that was taken back. Someone else may have had it, so don\'t rely on this signature.',
      SignState.bad => 'The signature doesn\'t belong to this commit. The commit was changed after it was signed, or somebody made it up.',
      SignState.unknown when kind == SignKind.ssh && sign.key.isEmpty =>
        'Git can\'t check SSH signatures yet, because it has no list of people and their keys. Make such a file and name it in git\'s setting gpg.ssh.allowedSignersFile.',
      SignState.unknown when _gitHub.any(sign.key.endsWith) => 'GitHub signed this for someone who used its website. To check it, import GitHub\'s own key from github.com/web-flow.gpg into GPG.',
      SignState.unknown when kind == SignKind.x509 => 'Git couldn\'t check this. It needs the program gpgsm and the certificate of whoever signed.',
      SignState.unknown => 'Git couldn\'t check this. Most likely the key isn\'t on this computer. Ask whoever made the commit for their public key and import it into GPG.',
    };
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SignMark(sign.state, onPaper: true, size: 26),
            const SizedBox(width: 12),
            Expanded(
              child: Text(signWord(sign.state), style: Type.display(28, color: Ink.ink)),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(_says, style: Type.ui(color: Ink.dim)),
        if (sign.key.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(switch (kind) {
            SignKind.ssh => 'SSH key',
            SignKind.pgp => 'GPG key',
            SignKind.x509 => 'Certificate',
          }, style: Type.ui(weight: FontWeight.w600, color: Ink.ink)),
          const SizedBox(height: 4),
          Text(sign.key, style: Type.mono(14, color: Ink.dim)),
        ],
        const SizedBox(height: 22),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PaperButton('Close', solid: true, height: 48, onTap: () => Navigator.of(context).pop()),
            if (sign.key.isNotEmpty)
              PaperButton(
                'Copy the key\'s name',
                height: 48,
                onTap: () {
                  Navigator.of(context).pop();
                  Clipboard.setData(ClipboardData(text: sign.key));
                  shell.say(const Message('Copied the key\'s name'));
                },
              ),
          ],
        ),
      ],
    ),
  );
}
