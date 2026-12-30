import 'package:flutter/material.dart';

import '../core/models.dart';

/// 投票表单提交结果，供聊天页调用 TdAccount.sendPoll。
class PollDraft {
  const PollDraft({
    required this.question,
    required this.options,
    required this.anonymous,
    required this.allowsMultipleAnswers,
    required this.quiz,
    required this.correctOptionIndex,
  });

  final String question;
  final List<String> options;
  final bool anonymous;
  final bool allowsMultipleAnswers;
  final bool quiz;
  final int correctOptionIndex;
}

/// 打开「创建投票 / 测验」对话框。
Future<PollDraft?> showPollComposer(BuildContext context) {
  return showDialog<PollDraft>(
    context: context,
    builder: (_) => const _PollComposerDialog(),
  );
}

class _PollComposerDialog extends StatefulWidget {
  const _PollComposerDialog();

  @override
  State<_PollComposerDialog> createState() => _PollComposerDialogState();
}

class _PollComposerDialogState extends State<_PollComposerDialog> {
  final TextEditingController _questionCtrl = TextEditingController();
  final List<TextEditingController> _optionCtrls = [
    TextEditingController(),
    TextEditingController(),
  ];
  bool _anonymous = true;
  bool _multiple = false;
  bool _quiz = false;
  int _correctIndex = 0;
  String? _error;

  @override
  void dispose() {
    _questionCtrl.dispose();
    for (final c in _optionCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _addOption() {
    if (_optionCtrls.length >= 10) return;
    setState(() {
      _optionCtrls.add(TextEditingController());
      _error = null;
    });
  }

  void _removeOption(int index) {
    if (_optionCtrls.length <= 2) return;
    setState(() {
      _optionCtrls.removeAt(index).dispose();
      if (_correctIndex >= _optionCtrls.length) {
        _correctIndex = _optionCtrls.length - 1;
      } else if (_correctIndex > index) {
        _correctIndex--;
      }
      _error = null;
    });
  }

  void _submit() {
    final question = _questionCtrl.text.trim();
    final options = _optionCtrls.map((c) => c.text.trim()).toList();
    if (question.isEmpty) {
      setState(() => _error = '请输入投票问题');
      return;
    }
    if (options.any((e) => e.isEmpty)) {
      setState(() => _error = '请填写所有选项，或删除不需要的选项');
      return;
    }
    if (options.toSet().length != options.length) {
      setState(() => _error = '投票选项不能重复');
      return;
    }
    var correct = -1;
    if (_quiz) {
      if (_correctIndex < 0 || _correctIndex >= options.length) {
        setState(() => _error = '请选择测验的正确答案');
        return;
      }
      correct = _correctIndex;
    }
    Navigator.of(context).pop(
      PollDraft(
        question: question,
        options: options,
        anonymous: _anonymous,
        allowsMultipleAnswers: _multiple,
        quiz: _quiz,
        correctOptionIndex: correct,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.poll_outlined, color: scheme.primary, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '创建投票',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _questionCtrl,
                        maxLength: 255,
                        decoration: const InputDecoration(
                          labelText: '问题',
                          hintText: '想问大家什么？',
                          counterText: '',
                        ),
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < _optionCtrls.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _optionCtrls[i],
                                  maxLength: 100,
                                  decoration: InputDecoration(
                                    labelText: '选项 ${i + 1}',
                                    counterText: '',
                                    isDense: true,
                                  ),
                                  onChanged: (_) {
                                    if (_error != null) {
                                      setState(() => _error = null);
                                    }
                                  },
                                ),
                              ),
                              if (_optionCtrls.length > 2)
                                IconButton(
                                  tooltip: '删除选项',
                                  onPressed: () => _removeOption(i),
                                  icon: const Icon(
                                    Icons.remove_circle_outline_rounded,
                                    size: 20,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (_optionCtrls.length < 10)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: _addOption,
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('添加选项'),
                          ),
                        ),
                      const SizedBox(height: 4),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('匿名投票'),
                        subtitle: const Text('关闭后其他成员可以看到谁投了票'),
                        value: _anonymous,
                        onChanged: (v) => setState(() => _anonymous = v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('允许多选'),
                        subtitle: Text(_quiz ? '测验只能有唯一正确答案' : '成员可以同时选择多个选项'),
                        value: _multiple,
                        onChanged: _quiz
                            ? null
                            : (v) => setState(() => _multiple = v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('设为测验'),
                        subtitle: const Text('标记一个正确答案，投票后显示结果'),
                        value: _quiz,
                        onChanged: (v) {
                          setState(() {
                            _quiz = v;
                            if (v) _multiple = false;
                          });
                        },
                      ),
                      if (_quiz) ...[
                        const SizedBox(height: 4),
                        Text(
                          '正确答案',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < _optionCtrls.length; i++)
                              ChoiceChip(
                                label: Text('选项 ${i + 1}'),
                                selected: _correctIndex == i,
                                onSelected: (_) =>
                                    setState(() => _correctIndex = i),
                              ),
                          ],
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          style: TextStyle(
                            color: scheme.error,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _submit, child: const Text('发布投票')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 聊天气泡里的投票 / 测验视图：展示票数、百分比与正确选项，并允许点击投票。
class PollMessageView extends StatefulWidget {
  const PollMessageView({
    super.key,
    required this.poll,
    required this.foreground,
    required this.onVote,
    this.onRefresh,
    this.onStop,
  });

  final TgPoll poll;
  final Color foreground;
  final Future<void> Function(List<String> optionValues) onVote;
  final Future<void> Function()? onRefresh;
  final Future<void> Function()? onStop;

  @override
  State<PollMessageView> createState() => _PollMessageViewState();
}

class _PollMessageViewState extends State<PollMessageView> {
  Set<String> _selected = <String>{};
  bool _busy = false;
  bool _refreshing = false;
  bool _stopping = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selected = widget.poll.chosenOptionValues.toSet();
  }

  @override
  void didUpdateWidget(covariant PollMessageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_busy && oldWidget.poll != widget.poll) {
      _selected = widget.poll.chosenOptionValues.toSet();
    }
  }

  Future<void> _submit(List<String> values) async {
    if (_busy || widget.poll.isClosed || values.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onVote(values);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _selected = widget.poll.chosenOptionValues.toSet();
        });
      }
    }
  }

  Future<void> _refresh() async {
    final onRefresh = widget.onRefresh;
    if (onRefresh == null || _busy || _refreshing || widget.poll.isClosed) {
      return;
    }
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      await onRefresh();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _stop() async {
    final onStop = widget.onStop;
    if (onStop == null || _busy || _stopping || widget.poll.isClosed) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('截止投票'),
        content: const Text('截止后成员将不能再投票，已投的结果会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('截止'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _stopping = true;
      _error = null;
    });
    try {
      await onStop();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  void _tapOption(TgPollOption option) {
    if (_busy || widget.poll.isClosed) return;
    if (option.optionValue.isEmpty) {
      setState(() => _error = '该投票缺少选项标识，请稍后重新打开会话');
      return;
    }
    if (widget.poll.allowsMultipleAnswers) {
      setState(() {
        if (!_selected.remove(option.optionValue)) {
          _selected.add(option.optionValue);
        }
        _error = null;
      });
    } else {
      if (option.isChosen) return;
      _submit([option.optionValue]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final poll = widget.poll;
    final fg = widget.foreground;
    final accent = scheme.primary;
    final showResults = poll.alreadyVoted || poll.isClosed;
    final revealCorrect = poll.isQuiz && showResults;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                poll.isQuiz ? Icons.quiz_outlined : Icons.poll_outlined,
                size: 17,
                color: fg.withValues(alpha: 0.8),
              ),
              const SizedBox(width: 6),
              Text(
                poll.isQuiz ? '测验' : '投票',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: fg.withValues(alpha: 0.8),
                ),
              ),
              const Spacer(),
              Text(
                poll.isAnonymous ? '匿名' : '公开',
                style: TextStyle(
                  fontSize: 11.5,
                  color: fg.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            poll.question,
            style: TextStyle(
              fontSize: 15.5,
              height: 1.35,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
          const SizedBox(height: 10),
          for (final option in poll.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: _optionTile(
                option: option,
                showResults: showResults,
                revealCorrect: revealCorrect,
                accent: accent,
                fg: fg,
              ),
            ),
          if (poll.allowsMultipleAnswers && !poll.isClosed) ...[
            const SizedBox(height: 1),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(
                onPressed: _busy || _selected.isEmpty
                    ? null
                    : () => _submit(_selected.toList()),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                ),
                child: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('提交投票'),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(
              _error!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.error,
              ),
            ),
          ],
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${poll.totalVoterCount} 人已投',
                  style: TextStyle(
                    fontSize: 12,
                    color: fg.withValues(alpha: 0.66),
                  ),
                ),
              ),
              if (widget.onStop != null && !poll.isClosed)
                SizedBox(
                  width: 30,
                  height: 30,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    tooltip: '截止投票',
                    onPressed: (_busy || _stopping || _refreshing) ? null : _stop,
                    icon: _stopping
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            Icons.lock_clock_outlined,
                            size: 17,
                            color: fg.withValues(alpha: 0.72),
                          ),
                  ),
                ),
              if (widget.onRefresh != null && !poll.isClosed)
                SizedBox(
                  width: 30,
                  height: 30,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    tooltip: '刷新投票结果',
                    onPressed: (_busy || _refreshing) ? null : _refresh,
                    icon: _refreshing
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            Icons.refresh_rounded,
                            size: 17,
                            color: fg.withValues(alpha: 0.72),
                          ),
                  ),
                ),
              if (_busy)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (poll.isClosed)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '已截止',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: fg.withValues(alpha: 0.72),
                    ),
                  ),
                ),
            ],
          ),
          if (poll.isQuiz &&
              poll.explanation.isNotEmpty &&
              (poll.isClosed || poll.alreadyVoted)) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '解析：${poll.explanation}',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  color: fg.withValues(alpha: 0.86),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _optionTile({
    required TgPollOption option,
    required bool showResults,
    required bool revealCorrect,
    required Color accent,
    required Color fg,
  }) {
    final multiple = widget.poll.allowsMultipleAnswers;
    final chosen = multiple
        ? _selected.contains(option.optionValue)
        : option.isChosen;
    final disabled = _busy || widget.poll.isClosed;
    final pct = (option.votePercentage.clamp(0, 100) / 100.0).toDouble();
    final isCorrect = revealCorrect && option.isCorrect;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: disabled ? null : () => _tapOption(option),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: chosen ? accent : fg.withValues(alpha: 0.18),
                width: chosen ? 1.4 : 1,
              ),
              color: fg.withValues(alpha: 0.035),
            ),
            child: Stack(
              children: [
                if (showResults)
                  Positioned.fill(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: pct,
                        child: Container(
                          color: (isCorrect ? accent : fg).withValues(
                            alpha: isCorrect ? 0.18 : 0.09,
                          ),
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        multiple
                            ? (chosen
                                  ? Icons.check_box_rounded
                                  : Icons.check_box_outline_blank_rounded)
                            : (chosen
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_unchecked_rounded),
                        size: 18,
                        color: chosen ? accent : fg.withValues(alpha: 0.5),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          option.text,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.3,
                            fontWeight: chosen
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: fg,
                          ),
                        ),
                      ),
                      if (isCorrect) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: accent,
                        ),
                      ],
                      if (showResults) ...[
                        const SizedBox(width: 6),
                        Text(
                          '${option.votePercentage}%',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: fg.withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
