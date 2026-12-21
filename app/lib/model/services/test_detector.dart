/// Parole chiave per riconoscere verifiche e prove scolastiche.
const schoolTestKeywords = [
  'verifica',
  'test',
  'interrogazione',
  'compito in classe',
  'esame',
  'quiz',
  'prova',
];

/// Vero se il testo contiene parole riconducibili a una verifica/prova.
bool hasSchoolKeywordText(String text) {
  final normalized = text.toLowerCase();
  return schoolTestKeywords.any(normalized.contains);
}
