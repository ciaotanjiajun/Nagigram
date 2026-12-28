import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/web_page_translator.dart';
import 'language_picker.dart';
import 'linkified_text.dart';
import 'settings_widgets.dart';
import 'translator_labels.dart';

/// 网页外链正文翻译：抓取网页可读正文后交给当前翻译服务商翻译。
class WebTranslatePage extends StatefulWidget {
  const WebTranslatePage({super.key, required this.state, this.initialUrl});

  final AppState state;
  final String? initialUrl;

  @override
  State<WebTranslatePage> createState() => _WebTranslatePageState();
}

class _WebTranslatePageState extends State<WebTranslatePage> {
  late final TextEditingController _urlCtrl;
  late String _lang;
  bool _loading = false;
  bool _showOriginal = false;
  String _stage = '';
  WebArticle? _article;
  String? _translation;
  String? _error;

  @override
  void initState() {
    super.initState();
    _lang = widget.state.targetLang;
    _urlCtrl = TextEditingController(text: widget.initialUrl?.trim() ?? '');
    if ((widget.initialUrl ?? '').trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _translate();
      });
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickLang() async {
    final picked = await showLanguagePicker(
      context,
      selected: _lang,
      title: '翻译为',
    );
    if (picked != null) setState(() => _lang = picked);
  }

  Future<void> _translate() async {
    final input = _urlCtrl.text.trim();
    if (input.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('先粘贴网页链接')));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _stage = '正在读取网页…';
      _article = null;
      _translation = null;
      _showOriginal = false;
    });
    try {
      final article = await fetchWebArticle(input);
      if (!mounted) return;
      setState(() {
        _article = article;
        _stage = '正在翻译正文…';
      });
      final translated = await widget.state.translate(
        article.text,
        targetLang: _lang,
      );
      if (!mounted) return;
      setState(() {
        _translation = translated;
        _loading = false;
        _stage = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _stage = '';
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final article = _article;
    final translation = _translation;
    return Scaffold(
      appBar: AppBar(title: const Text('网页翻译')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '网页正文',
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: TextField(
                      controller: _urlCtrl,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.go,
                      onSubmitted: (_) {
                        if (!_loading) _translate();
                      },
                      decoration: const InputDecoration(
                        hintText: '粘贴网页链接',
                        prefixIcon: Icon(Icons.link_rounded, size: 20),
                      ),
                    ),
                  ),
                  SettingsRow(
                    icon: Icons.language_rounded,
                    title: '目标语言',
                    trailingText: TranslatorLabels.labelOf(_lang),
                    showChevron: true,
                    onTap: _pickLang,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: FilledButton.icon(
                      onPressed: _loading ? null : _translate,
                      icon: _loading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.translate_rounded, size: 18),
                      label: Text(
                        _loading ? (_stage.isEmpty ? '翻译中…' : _stage) : '翻译网页',
                      ),
                    ),
                  ),
                ],
              ),
              if (_loading && article == null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Column(
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(
                        _stage.isEmpty ? '正在处理…' : _stage,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_error != null)
                SettingsGroupCard(
                  title: '翻译失败',
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                      child: Text(
                        _error!,
                        style: TextStyle(fontSize: 13.5, color: scheme.error),
                      ),
                    ),
                  ],
                ),
              if (article != null && translation != null)
                SettingsGroupCard(
                  title: '译文',
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            article.title,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  [
                                    if (article.siteName.isNotEmpty)
                                      article.siteName,
                                    article.url,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () => openLinkUrl(article.url),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(0, 28),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                child: const Text('打开原网页'),
                              ),
                            ],
                          ),
                          if (article.truncated)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '正文较长，已截取前段翻译',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.tertiary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                      child: SelectableText(
                        translation,
                        style: const TextStyle(fontSize: 14.5, height: 1.55),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                      child: Row(
                        children: [
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => _showOriginal = !_showOriginal),
                            icon: Icon(
                              _showOriginal
                                  ? Icons.visibility_off_outlined
                                  : Icons.article_outlined,
                              size: 16,
                            ),
                            label: Text(_showOriginal ? '隐藏原文' : '查看原文'),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: translation),
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('译文已复制')),
                                );
                              }
                            },
                            icon: const Icon(Icons.copy_rounded, size: 16),
                            label: const Text('复制译文'),
                          ),
                        ],
                      ),
                    ),
                    if (_showOriginal) ...[
                      Divider(
                        height: 1,
                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                        child: SelectableText(
                          article.text,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
