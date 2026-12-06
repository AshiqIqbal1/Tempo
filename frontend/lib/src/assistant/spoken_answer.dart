/// What a person said when voice mode asked "Did I hear that right?".
enum SpokenAnswer {
  /// Send the sentence as it was heard.
  yes,

  /// Throw it away and listen again.
  no,

  /// Neither: most likely the sentence said again.
  other,
}

const _yes = {
  'yes',
  'yeah',
  'yep',
  'yup',
  'sure',
  'correct',
  'right',
  'thats right',
  'that is right',
  'go ahead',
  'do it',
  'send it',
  'okay',
  'ok',
};

const _no = {
  'no',
  'nope',
  'nah',
  'wrong',
  'cancel',
  'never mind',
  'nevermind',
  'try again',
  'thats wrong',
  'that is wrong',
  'not right',
};

/// Reads [text] as an answer to a yes or no question. Only the whole phrase
/// counts, so "no more rain" is a sentence and not a no.
SpokenAnswer readAnswer(String text) {
  final plain = text
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (_yes.contains(plain)) return SpokenAnswer.yes;
  if (_no.contains(plain)) return SpokenAnswer.no;
  return SpokenAnswer.other;
}
