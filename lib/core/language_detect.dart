/// 自动翻译前的本地语言判定。
///
/// 规则：只有「纯非目标语言」文本才自动翻译；
/// - 目标语言文本不翻译；
/// - 目标语言夹杂其他语言不翻译；
/// - 只有符号、数字、链接、表情或无法判断的内容不自动翻译。
///
/// 手动点击翻译不受这里限制。
class AutoTranslateLanguage {
  const AutoTranslateLanguage._();

  static bool shouldAutoTranslate({
    required String text,
    required String targetLang,
  }) {
    final target = _normalizeLang(targetLang);
    final cleaned = _stripNeutral(text);
    if (cleaned.trim().isEmpty) return false;

    final counts = _ScriptCounts.scan(cleaned);
    if (counts.total == 0) return false;

    final targetGroups = _targetGroups(target);
    if (targetGroups.contains('latin')) {
      return _latinShouldTranslate(cleaned, counts, target);
    }

    final groups = _languageGroups(cleaned, counts);
    if (groups.isEmpty) return false;

    // 只要出现目标语言（即使同时夹杂其他语言）就不自动翻译。
    if (groups.any(targetGroups.contains)) return false;
    return true;
  }

  static bool _latinShouldTranslate(
    String text,
    _ScriptCounts counts,
    String target,
  ) {
    final hasLatin = counts.latin > 0;
    final hasOther = counts.total > counts.latin;
    if (hasOther) {
      // 目标语言使用拉丁字母：拉丁字母和非拉丁文字同时出现视为混杂，不翻译；
      // 纯非拉丁文字（如纯中文、纯日文、纯俄文）属于非目标语言，可以翻译。
      return !hasLatin;
    }
    if (!hasLatin) return false;

    final scores = _latinScores(text);
    final targetScore = scores[target] ?? 0;
    if (targetScore >= 1) return false;
    var bestOther = 0.0;
    for (final entry in scores.entries) {
      if (entry.key == target) continue;
      if (entry.value > bestOther) bestOther = entry.value;
    }
    // 只有能明确识别为其他拉丁语系语言时才翻译；无法判断的短文本或专名跳过。
    return bestOther >= 1;
  }

  static Set<String> _languageGroups(String text, _ScriptCounts c) {
    final groups = <String>{};
    // 假名出现时，汉字属于日文的一部分，不再单独算作中文。
    if (c.kana > 0) {
      groups.add('ja');
    } else if (c.han > 0) {
      groups.add('zh');
    }
    if (c.hangul > 0) groups.add('ko');
    if (c.latin > 0) groups.add('latin');
    if (c.cyrillic > 0) groups.addAll(_cyrillicGroups(text));
    if (c.arabic > 0) groups.addAll(_arabicGroups(text));
    if (c.greek > 0) groups.add('el');
    if (c.hebrew > 0) groups.add('hebrew');
    if (c.devanagari > 0) groups.add('devanagari');
    if (c.bengali > 0) groups.add('bengali');
    if (c.gurmukhi > 0) groups.add('gurmukhi');
    if (c.gujarati > 0) groups.add('gujarati');
    if (c.oriya > 0) groups.add('oriya');
    if (c.tamil > 0) groups.add('tamil');
    if (c.telugu > 0) groups.add('telugu');
    if (c.kannada > 0) groups.add('kannada');
    if (c.malayalam > 0) groups.add('malayalam');
    if (c.sinhala > 0) groups.add('sinhala');
    if (c.thai > 0) groups.add('th');
    if (c.lao > 0) groups.add('lo');
    if (c.myanmar > 0) groups.add('my');
    if (c.khmer > 0) groups.add('km');
    if (c.georgian > 0) groups.add('ka');
    if (c.armenian > 0) groups.add('hy');
    if (c.ethiopic > 0) groups.add('ethiopic');
    if (c.other > 0) groups.add('other');
    return groups;
  }

  static Set<String> _cyrillicGroups(String text) {
    final runes = text.toLowerCase().runes.toSet();
    bool any(String chars) => chars.runes.any(runes.contains);
    final out = <String>{};
    if (any('әғқңұһ')) out.add('kk');
    if (any('іїєґ')) out.add('uk');
    if (any('ў')) out.add('be');
    if (any('ћђљњџ')) out.add('sr');
    if (any('ѓќѕ')) out.add('mk');
    if (any('ыэёъ')) out.add('ru');
    if (out.isEmpty) out.add('cyrillic');
    return out;
  }

  static Set<String> _arabicGroups(String text) {
    final runes = text.runes.toSet();
    bool any(String chars) => chars.runes.any(runes.contains);
    final out = <String>{};
    if (any('پچژگ')) out.add('fa');
    if (any('ٹڈڑںے')) out.add('ur');
    if (out.isEmpty) out.add('arabic');
    return out;
  }

  static Set<String> _targetGroups(String lang) {
    const map = <String, Set<String>>{
      'zh': {'zh'},
      'ja': {'ja'},
      'ko': {'ko'},
      'ru': {'ru', 'cyrillic'},
      'uk': {'uk', 'cyrillic'},
      'be': {'be', 'cyrillic'},
      'bg': {'bg', 'cyrillic'},
      'mk': {'mk', 'cyrillic'},
      'sr': {'sr', 'cyrillic'},
      'kk': {'kk', 'cyrillic'},
      'ky': {'ky', 'cyrillic'},
      'mn': {'mn', 'cyrillic'},
      'tg': {'tg', 'cyrillic'},
      'tt': {'tt', 'cyrillic'},
      'ba': {'ba', 'cyrillic'},
      'ab': {'cyrillic'},
      'av': {'cyrillic'},
      'ce': {'cyrillic'},
      'cv': {'cyrillic'},
      'kbd': {'cyrillic'},
      'kom': {'cyrillic'},
      'mhr': {'cyrillic'},
      'mrj': {'cyrillic'},
      'myv': {'cyrillic'},
      'os': {'cyrillic'},
      'sah': {'cyrillic'},
      'udm': {'cyrillic'},
      'ar': {'ar', 'arabic'},
      'fa': {'fa', 'arabic'},
      'ur': {'ur', 'arabic'},
      'ps': {'ps', 'arabic'},
      'ug': {'ug', 'arabic'},
      'sd': {'sd', 'arabic'},
      'ckb': {'ckb', 'arabic'},
      'he': {'hebrew'},
      'yi': {'hebrew'},
      'hi': {'devanagari'},
      'mr': {'devanagari'},
      'ne': {'devanagari'},
      'sa': {'devanagari'},
      'mai': {'devanagari'},
      'bho': {'devanagari'},
      'doi': {'devanagari'},
      'gom': {'devanagari'},
      'bn': {'bengali'},
      'as': {'bengali'},
      'pa': {'gurmukhi'},
      'gu': {'gujarati'},
      'or': {'oriya'},
      'ta': {'tamil'},
      'te': {'telugu'},
      'kn': {'kannada'},
      'ml': {'malayalam'},
      'si': {'sinhala'},
      'th': {'th'},
      'lo': {'lo'},
      'my': {'my'},
      'km': {'km'},
      'ka': {'ka'},
      'hy': {'hy'},
      'am': {'ethiopic'},
      'ti': {'ethiopic'},
      'dv': {'other'},
    };
    return map[lang] ?? const {'latin'};
  }

  static String _normalizeLang(String lang) {
    final lower = lang.trim().toLowerCase().replaceAll('_', '-');
    if (lower.isEmpty) return 'zh';
    return lower.split('-').first;
  }

  static String _stripNeutral(String text) {
    var out = text;
    out = out.replaceAll(RegExp(r'```[\s\S]*?```|~~~[\s\S]*?~~~'), ' ');
    out = out.replaceAll(RegExp(r'`[^`\n]*`'), ' ');
    out = out.replaceAll(RegExp(r'https?://[^\s<>()\[\]]+'), ' ');
    out = out.replaceAll(RegExp(r'\bwww\.[^\s<>]+'), ' ');
    out = out.replaceAll(
      RegExp(r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b'),
      ' ',
    );
    out = out.replaceAll(RegExp(r'(^|\s)@[A-Za-z][A-Za-z0-9_]{2,}'), ' ');
    out = out.replaceAll(RegExp(r'(^|\s)#[^\s#]+'), ' ');
    return out;
  }

  // ─────────────── Latin language profiles ───────────────

  static const _latinStopwords = <String, Set<String>>{
    'en': {
      'hello',
      'hi',
      'hey',
      'the',
      'this',
      'that',
      'these',
      'those',
      'is',
      'are',
      'am',
      'was',
      'were',
      'be',
      'been',
      'have',
      'has',
      'had',
      'do',
      'does',
      'did',
      'you',
      'your',
      'yours',
      'i',
      'me',
      'my',
      'we',
      'us',
      'our',
      'they',
      'them',
      'their',
      'he',
      'she',
      'it',
      'what',
      'which',
      'who',
      'when',
      'where',
      'why',
      'how',
      'and',
      'or',
      'but',
      'if',
      'then',
      'than',
      'because',
      'not',
      'yes',
      'with',
      'without',
      'for',
      'from',
      'to',
      'of',
      'in',
      'on',
      'at',
      'by',
      'about',
      'as',
      'into',
      'over',
      'after',
      'before',
      'will',
      'would',
      'can',
      'could',
      'should',
      'may',
      'might',
      'must',
      'please',
      'thanks',
      'thank',
      'sorry',
      'good',
      'morning',
      'evening',
      'night',
      'welcome',
      'bye',
      'goodbye',
      'love',
      'want',
      'need',
      'know',
      'think',
      'going',
      'get',
      'got',
      'make',
      'made',
      'say',
      'said',
      'tell',
      'told',
      'work',
      'time',
      'today',
      'tomorrow',
      'yesterday',
      'very',
      'just',
      'really',
      'here',
      'there',
      'one',
      'two',
      'all',
      'some',
      'any',
      'much',
      'many',
      'more',
      'most',
      'also',
      'too',
      'only',
      'still',
      'again',
      'never',
      'always',
      'world',
      'test',
    },
    'fr': {
      'bonjour',
      'bonsoir',
      'salut',
      'merci',
      'oui',
      'non',
      'je',
      'tu',
      'il',
      'elle',
      'nous',
      'vous',
      'ils',
      'elles',
      'le',
      'la',
      'les',
      'des',
      'du',
      'un',
      'une',
      'et',
      'est',
      'sont',
      'suis',
      'es',
      'être',
      'avoir',
      'ai',
      'as',
      'avons',
      'avez',
      'ont',
      'dans',
      'sur',
      'sous',
      'avec',
      'sans',
      'pour',
      'par',
      'pas',
      'ne',
      'que',
      'qui',
      'quoi',
      'comment',
      'pourquoi',
      'où',
      'quand',
      'ce',
      'cette',
      'ces',
      'mon',
      'ma',
      'mes',
      'ton',
      'ta',
      'tes',
      'son',
      'sa',
      'ses',
      'notre',
      'votre',
      'leur',
      'tout',
      'tous',
      'toute',
      'monde',
      'très',
      'bien',
      'aussi',
      'mais',
      'ou',
      'donc',
      'car',
      'au',
      'aux',
      'en',
      'se',
      'beaucoup',
    },
    'es': {
      'hola',
      'gracias',
      'por',
      'favor',
      'bueno',
      'buenos',
      'días',
      'noches',
      'mañana',
      'tarde',
      'yo',
      'tú',
      'usted',
      'él',
      'ella',
      'nosotros',
      'ellos',
      'el',
      'los',
      'las',
      'una',
      'unos',
      'unas',
      'del',
      'con',
      'sin',
      'para',
      'que',
      'qué',
      'cómo',
      'como',
      'cuándo',
      'cuando',
      'dónde',
      'donde',
      'quién',
      'quien',
      'son',
      'soy',
      'eres',
      'está',
      'estás',
      'estoy',
      'están',
      'este',
      'esta',
      'esto',
      'estos',
      'estas',
      'mi',
      'mis',
      'tus',
      'sus',
      'todo',
      'todos',
      'muy',
      'pero',
      'más',
      'también',
      'porque',
      'mundo',
      'amigo',
      'amiga',
      'bien',
      'nada',
      'algo',
      'señor',
      'señora',
    },
    'de': {
      'hallo',
      'guten',
      'morgen',
      'tag',
      'abend',
      'nacht',
      'danke',
      'bitte',
      'ja',
      'nein',
      'ich',
      'du',
      'er',
      'sie',
      'wir',
      'ihr',
      'der',
      'die',
      'das',
      'den',
      'dem',
      'des',
      'ein',
      'eine',
      'einen',
      'einem',
      'einer',
      'und',
      'oder',
      'aber',
      'ist',
      'sind',
      'bin',
      'bist',
      'war',
      'werden',
      'wird',
      'habe',
      'hast',
      'hat',
      'haben',
      'nicht',
      'kein',
      'keine',
      'mit',
      'ohne',
      'für',
      'von',
      'zu',
      'im',
      'auf',
      'an',
      'aus',
      'bei',
      'nach',
      'über',
      'unter',
      'vor',
      'wie',
      'was',
      'wer',
      'wo',
      'wann',
      'warum',
      'weil',
      'dass',
      'wenn',
      'auch',
      'noch',
      'schon',
      'sehr',
      'gut',
      'welt',
      'geht',
      'dir',
      'mir',
      'uns',
      'euch',
    },
    'pt': {
      'olá',
      'oi',
      'bom',
      'boa',
      'dia',
      'tarde',
      'noite',
      'obrigado',
      'obrigada',
      'sim',
      'não',
      'eu',
      'tu',
      'você',
      'ele',
      'ela',
      'nós',
      'eles',
      'elas',
      'os',
      'as',
      'uma',
      'de',
      'do',
      'da',
      'dos',
      'das',
      'em',
      'no',
      'na',
      'nos',
      'nas',
      'para',
      'por',
      'com',
      'sem',
      'que',
      'qual',
      'como',
      'quando',
      'onde',
      'quem',
      'é',
      'são',
      'sou',
      'está',
      'estás',
      'estou',
      'estão',
      'isso',
      'isto',
      'este',
      'esta',
      'meu',
      'minha',
      'seu',
      'sua',
      'muito',
      'bem',
      'mas',
      'também',
      'porque',
      'mundo',
      'tudo',
    },
    'it': {
      'ciao',
      'buongiorno',
      'buonasera',
      'grazie',
      'sì',
      'io',
      'tu',
      'lui',
      'lei',
      'noi',
      'voi',
      'loro',
      'il',
      'lo',
      'la',
      'gli',
      'le',
      'uno',
      'di',
      'del',
      'della',
      'dei',
      'delle',
      'nel',
      'nella',
      'con',
      'senza',
      'per',
      'che',
      'cosa',
      'come',
      'quando',
      'dove',
      'chi',
      'è',
      'sono',
      'sei',
      'siamo',
      'siete',
      'questo',
      'questa',
      'questi',
      'queste',
      'mio',
      'mia',
      'tuo',
      'tua',
      'suo',
      'sua',
      'molto',
      'bene',
      'ma',
      'anche',
      'perché',
      'mondo',
      'tutto',
    },
    'nl': {
      'hallo',
      'hoi',
      'goedemorgen',
      'dank',
      'bedankt',
      'alsjeblieft',
      'ja',
      'nee',
      'ik',
      'jij',
      'hij',
      'zij',
      'wij',
      'jullie',
      'de',
      'het',
      'een',
      'en',
      'of',
      'maar',
      'is',
      'zijn',
      'ben',
      'bent',
      'was',
      'waren',
      'heb',
      'hebt',
      'heeft',
      'hebben',
      'niet',
      'geen',
      'met',
      'zonder',
      'voor',
      'van',
      'naar',
      'in',
      'op',
      'aan',
      'uit',
      'bij',
      'over',
      'onder',
      'hoe',
      'wat',
      'wie',
      'waar',
      'wanneer',
      'waarom',
      'omdat',
      'dat',
      'als',
      'ook',
      'nog',
      'al',
      'zeer',
      'goed',
      'wereld',
      'gaat',
      'mij',
      'ons',
    },
    'pl': {
      'cześć',
      'dzień',
      'dobry',
      'dziękuję',
      'proszę',
      'tak',
      'nie',
      'ja',
      'ty',
      'on',
      'ona',
      'my',
      'wy',
      'oni',
      'to',
      'że',
      'jest',
      'są',
      'jestem',
      'jesteś',
      'być',
      'mam',
      'masz',
      'ma',
      'mamy',
      'macie',
      'mają',
      'i',
      'lub',
      'ale',
      'w',
      'na',
      'z',
      'do',
      'od',
      'dla',
      'bez',
      'po',
      'przez',
      'jak',
      'co',
      'kto',
      'gdzie',
      'kiedy',
      'dlaczego',
      'bo',
      'ten',
      'ta',
      'te',
      'mój',
      'moja',
      'twój',
      'twoja',
      'jego',
      'jej',
      'nasz',
      'wasz',
      'bardzo',
      'dobrze',
      'świat',
    },
    'tr': {
      'merhaba',
      'selam',
      'günaydın',
      'teşekkür',
      'teşekkürler',
      'sağol',
      'evet',
      'hayır',
      'ben',
      'sen',
      'o',
      'biz',
      'siz',
      'onlar',
      'bu',
      'şu',
      've',
      'veya',
      'ama',
      'bir',
      'iki',
      'için',
      'ile',
      'de',
      'da',
      'ne',
      'nasıl',
      'nerede',
      'neden',
      'çünkü',
      'var',
      'yok',
      'çok',
      'iyi',
      'dünya',
      'nasılsın',
      'beni',
      'seni',
    },
    'vi': {
      'xin',
      'chào',
      'cảm',
      'ơn',
      'bạn',
      'tôi',
      'anh',
      'chị',
      'em',
      'chúng',
      'ta',
      'họ',
      'là',
      'có',
      'không',
      'được',
      'một',
      'hai',
      'và',
      'hoặc',
      'nhưng',
      'vì',
      'cho',
      'của',
      'trong',
      'ngoài',
      'trên',
      'dưới',
      'với',
      'khi',
      'nào',
      'gì',
      'sao',
      'tại',
      'rất',
      'tốt',
      'thế',
      'giới',
      'khỏe',
    },
    'id': {
      'halo',
      'selamat',
      'pagi',
      'siang',
      'malam',
      'terima',
      'kasih',
      'ya',
      'tidak',
      'saya',
      'kamu',
      'anda',
      'dia',
      'kami',
      'kita',
      'mereka',
      'ini',
      'itu',
      'dan',
      'atau',
      'tetapi',
      'ada',
      'dengan',
      'tanpa',
      'untuk',
      'dari',
      'ke',
      'di',
      'pada',
      'dalam',
      'bagaimana',
      'apa',
      'siapa',
      'kapan',
      'dimana',
      'mengapa',
      'karena',
      'sangat',
      'baik',
      'dunia',
    },
    'sv': {
      'hej',
      'god',
      'morgon',
      'kväll',
      'natt',
      'tack',
      'ja',
      'nej',
      'jag',
      'du',
      'han',
      'hon',
      'vi',
      'ni',
      'de',
      'det',
      'den',
      'ett',
      'en',
      'och',
      'eller',
      'men',
      'är',
      'var',
      'vara',
      'har',
      'hade',
      'inte',
      'ingen',
      'med',
      'utan',
      'för',
      'från',
      'till',
      'på',
      'i',
      'om',
      'under',
      'hur',
      'vad',
      'vem',
      'när',
      'varför',
      'eftersom',
      'att',
      'som',
      'också',
      'mycket',
      'bra',
      'värld',
    },
    'cs': {
      'ahoj',
      'dobrý',
      'den',
      'děkuji',
      'prosím',
      'ano',
      'ne',
      'já',
      'ty',
      'on',
      'ona',
      'my',
      'vy',
      'oni',
      'je',
      'jsou',
      'jsem',
      'jsi',
      'být',
      'mám',
      'máš',
      'má',
      'máme',
      'mají',
      'a',
      'nebo',
      'ale',
      'v',
      'na',
      's',
      'do',
      'od',
      'pro',
      'bez',
      'po',
      'přes',
      'jak',
      'co',
      'kdo',
      'kde',
      'kdy',
      'proč',
      'protože',
      'ten',
      'ta',
      'to',
      'můj',
      'moje',
      'tvůj',
      'jeho',
      'její',
      'náš',
      'váš',
      'velmi',
      'dobře',
      'svět',
    },
    'ro': {
      'salut',
      'bună',
      'ziua',
      'dimineața',
      'seara',
      'mulțumesc',
      'te',
      'rog',
      'da',
      'nu',
      'eu',
      'tu',
      'el',
      'ea',
      'noi',
      'voi',
      'ei',
      'ele',
      'este',
      'sunt',
      'ești',
      'fi',
      'am',
      'ai',
      'are',
      'avem',
      'aveți',
      'au',
      'și',
      'sau',
      'dar',
      'în',
      'pe',
      'cu',
      'fără',
      'pentru',
      'de',
      'la',
      'din',
      'cum',
      'ce',
      'cine',
      'unde',
      'când',
      'pentru că',
      'acest',
      'această',
      'meu',
      'mea',
      'tău',
      'ta',
      'său',
      'sa',
      'nostru',
      'vostru',
      'foarte',
      'bine',
      'lume',
    },
  };

  static const _latinCues = <String, String>{
    'es': 'ñ¿¡',
    'fr': 'œ',
    'de': 'ß',
    'pt': 'ãõ',
    'pl': 'łśźżćń',
    'tr': 'ğış',
    'vi': 'đơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ',
    'cs': 'řěů',
    'ro': 'ășț',
    'is': 'þð',
    'hu': 'őű',
  };

  static final Map<String, List<String>> _wordOwners = () {
    final owners = <String, List<String>>{};
    _latinStopwords.forEach((lang, words) {
      for (final word in words) {
        owners.putIfAbsent(word, () => <String>[]).add(lang);
      }
    });
    return owners;
  }();

  static final Map<int, List<String>> _cueOwners = () {
    final owners = <int, List<String>>{};
    _latinCues.forEach((lang, chars) {
      for (final rune in chars.runes) {
        owners.putIfAbsent(rune, () => <String>[]).add(lang);
      }
    });
    return owners;
  }();

  static Map<String, double> _latinScores(String text) {
    final scores = <String, double>{};
    final lower = text.toLowerCase();
    final tokenRe = RegExp(r"[a-zà-öø-ÿā-žąćęłńóśźżğış\u1e00-\u1eff]+");
    for (final match in tokenRe.allMatches(lower)) {
      final owners = _wordOwners[match.group(0)!];
      if (owners == null) continue;
      if (owners.length == 1) {
        final lang = owners.first;
        scores[lang] = (scores[lang] ?? 0) + 1;
      } else if (owners.length == 2) {
        for (final lang in owners) {
          scores[lang] = (scores[lang] ?? 0) + 0.35;
        }
      }
    }
    for (final rune in lower.runes) {
      final owners = _cueOwners[rune];
      if (owners == null) continue;
      if (owners.length == 1) {
        final lang = owners.first;
        scores[lang] = (scores[lang] ?? 0) + 1;
      } else if (owners.length == 2) {
        for (final lang in owners) {
          scores[lang] = (scores[lang] ?? 0) + 0.35;
        }
      }
    }
    return scores;
  }
}

class _ScriptCounts {
  int han = 0;
  int kana = 0;
  int hangul = 0;
  int latin = 0;
  int cyrillic = 0;
  int arabic = 0;
  int greek = 0;
  int hebrew = 0;
  int devanagari = 0;
  int bengali = 0;
  int gurmukhi = 0;
  int gujarati = 0;
  int oriya = 0;
  int tamil = 0;
  int telugu = 0;
  int kannada = 0;
  int malayalam = 0;
  int sinhala = 0;
  int thai = 0;
  int lao = 0;
  int myanmar = 0;
  int khmer = 0;
  int georgian = 0;
  int armenian = 0;
  int ethiopic = 0;
  int other = 0;

  int get total =>
      han +
      kana +
      hangul +
      latin +
      cyrillic +
      arabic +
      greek +
      hebrew +
      devanagari +
      bengali +
      gurmukhi +
      gujarati +
      oriya +
      tamil +
      telugu +
      kannada +
      malayalam +
      sinhala +
      thai +
      lao +
      myanmar +
      khmer +
      georgian +
      armenian +
      ethiopic +
      other;

  static final RegExp _letterRe = RegExp(r'^[\p{L}\p{M}]$', unicode: true);

  static _ScriptCounts scan(String text) {
    final result = _ScriptCounts();
    for (final rune in text.runes) {
      if (_isHan(rune)) {
        result.han++;
      } else if (_isKana(rune)) {
        result.kana++;
      } else if (_isHangul(rune)) {
        result.hangul++;
      } else if (_isLatin(rune)) {
        result.latin++;
      } else if (_isCyrillic(rune)) {
        result.cyrillic++;
      } else if (_isArabic(rune)) {
        result.arabic++;
      } else if (rune >= 0x0370 && rune <= 0x03ff ||
          rune >= 0x1f00 && rune <= 0x1fff) {
        result.greek++;
      } else if (rune >= 0x0590 && rune <= 0x05ff) {
        result.hebrew++;
      } else if (rune >= 0x0900 && rune <= 0x097f) {
        result.devanagari++;
      } else if (rune >= 0x0980 && rune <= 0x09ff) {
        result.bengali++;
      } else if (rune >= 0x0a00 && rune <= 0x0a7f) {
        result.gurmukhi++;
      } else if (rune >= 0x0a80 && rune <= 0x0aff) {
        result.gujarati++;
      } else if (rune >= 0x0b00 && rune <= 0x0b7f) {
        result.oriya++;
      } else if (rune >= 0x0b80 && rune <= 0x0bff) {
        result.tamil++;
      } else if (rune >= 0x0c00 && rune <= 0x0c7f) {
        result.telugu++;
      } else if (rune >= 0x0c80 && rune <= 0x0cff) {
        result.kannada++;
      } else if (rune >= 0x0d00 && rune <= 0x0d7f) {
        result.malayalam++;
      } else if (rune >= 0x0d80 && rune <= 0x0dff) {
        result.sinhala++;
      } else if (rune >= 0x0e00 && rune <= 0x0e7f) {
        result.thai++;
      } else if (rune >= 0x0e80 && rune <= 0x0eff) {
        result.lao++;
      } else if (rune >= 0x1000 && rune <= 0x109f) {
        result.myanmar++;
      } else if (rune >= 0x10a0 && rune <= 0x10ff) {
        result.georgian++;
      } else if (rune >= 0x0530 && rune <= 0x058f) {
        result.armenian++;
      } else if (rune >= 0x1200 && rune <= 0x137f) {
        result.ethiopic++;
      } else if (rune >= 0x1780 && rune <= 0x17ff) {
        result.khmer++;
      } else if (rune > 0x7f && _letterRe.hasMatch(String.fromCharCode(rune))) {
        result.other++;
      }
    }
    return result;
  }

  static bool _isHan(int r) =>
      (r >= 0x3400 && r <= 0x4dbf) ||
      (r >= 0x4e00 && r <= 0x9fff) ||
      (r >= 0xf900 && r <= 0xfaff) ||
      (r >= 0x20000 && r <= 0x2ebef) ||
      (r >= 0x30000 && r <= 0x323af);

  static bool _isKana(int r) =>
      (r >= 0x3040 && r <= 0x30ff) ||
      (r >= 0x31f0 && r <= 0x31ff) ||
      (r >= 0xff66 && r <= 0xff9f);

  static bool _isHangul(int r) =>
      (r >= 0x1100 && r <= 0x11ff) ||
      (r >= 0x3130 && r <= 0x318f) ||
      (r >= 0xac00 && r <= 0xd7af) ||
      (r >= 0xa960 && r <= 0xa97f) ||
      (r >= 0xd7b0 && r <= 0xd7ff);

  static bool _isLatin(int r) =>
      (r >= 0x41 && r <= 0x5a) ||
      (r >= 0x61 && r <= 0x7a) ||
      (r >= 0x00c0 && r <= 0x00d6) ||
      (r >= 0x00d8 && r <= 0x00f6) ||
      (r >= 0x00f8 && r <= 0x024f) ||
      (r >= 0x1e00 && r <= 0x1eff) ||
      (r >= 0x2c60 && r <= 0x2c7f) ||
      (r >= 0xa720 && r <= 0xa7ff) ||
      (r >= 0xab30 && r <= 0xab6f) ||
      (r >= 0xff21 && r <= 0xff3a) ||
      (r >= 0xff41 && r <= 0xff5a);

  static bool _isCyrillic(int r) =>
      (r >= 0x0400 && r <= 0x052f) ||
      (r >= 0x1c80 && r <= 0x1c8f) ||
      (r >= 0x2de0 && r <= 0x2dff) ||
      (r >= 0xa640 && r <= 0xa69f);

  static bool _isArabic(int r) =>
      (r >= 0x0600 && r <= 0x06ff) ||
      (r >= 0x0750 && r <= 0x077f) ||
      (r >= 0x08a0 && r <= 0x08ff) ||
      (r >= 0xfb50 && r <= 0xfdff) ||
      (r >= 0xfe70 && r <= 0xfeff);
}
