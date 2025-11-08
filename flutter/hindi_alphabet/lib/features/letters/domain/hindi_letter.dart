class HindiLetter {
  final String symbol;
  final String pronunciation;
  final String englishApprox;
  final String? type; // "vowel"|"consonant"
  final String? dependentForm;
  final String? hint;
  final String? example;
  final String? dependentFormExample;
  final String? exampleNounSlug;
  final String? exampleTranslitSlug;

  const HindiLetter({
    required this.symbol,
    required this.pronunciation,
    required this.englishApprox,
    this.type,
    this.dependentForm,
    this.hint,
    this.example,
    this.dependentFormExample,
    this.exampleNounSlug,
    this.exampleTranslitSlug,
  });

  String? get imageFileName {
    // Try noun+translit first (e.g., pomegranate_anar.png), then translit, then noun.
    final t = exampleTranslitSlug?.trim();
    final n = exampleNounSlug?.trim();

    if (n != null && n.isNotEmpty && t != null && t.isNotEmpty) {
      return 'assets/images/${n}_${t}.png';
    }
    if (t != null && t.isNotEmpty) {
      return 'assets/images/${t}.png';
    }
    if (n != null && n.isNotEmpty) {
      return 'assets/images/${n}.png';
    }
    return null;
  }
}
