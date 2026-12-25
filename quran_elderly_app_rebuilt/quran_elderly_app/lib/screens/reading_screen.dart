import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';

import '../models/quran_models.dart';
import '../services/progress_store.dart';
import '../theme/app_theme.dart';
import '../widgets/missing_font_notice.dart';
import '../widgets/original_text_scaler_scope.dart';
import 'reader_content.dart';

class ReadingScreen extends StatefulWidget {
  const ReadingScreen({
    super.key,
    required this.riwaya,
    required this.surahs,
    required this.allVerses,
    required this.initialSurah,
    required this.pageLines,
    required this.currentPage,
    required this.startAyah,
    this.startVerseId,
    required this.fontSize,
    required this.readingMode,
    required this.fontAvailable,
    required this.palette,
    required this.progressStore,
    required this.bookmark,
    required this.onFontSizeChanged,
    required this.onOpenIndex,
    required this.onOpenSettings,
    required this.onGoToBookmark,
    required this.onBookmarkSaved,
    required this.onPageChanged,
    required this.onPositionChanged,
    required this.loadPageLines,
  });

  final Riwaya riwaya;
  final List<Surah> surahs;
  final List<Verse> allVerses;
  final Surah initialSurah;
  final List<PageLine> pageLines;
  final int currentPage;
  final int startAyah;
  final int? startVerseId;
  final double fontSize;
  final ReadingMode readingMode;
  final bool fontAvailable;
  final AppPalette palette;
  final ProgressStore progressStore;
  final ReadingPosition? bookmark;
  final ValueChanged<double> onFontSizeChanged;
  final VoidCallback onOpenIndex;
  final VoidCallback onOpenSettings;
  final VoidCallback onGoToBookmark;
  final ValueChanged<ReadingPosition> onBookmarkSaved;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<ReadingPosition> onPositionChanged;
  final Future<List<PageLine>> Function(int page) loadPageLines;

  @override
  State<ReadingScreen> createState() => _ReadingScreenState();
}

class _ReadingScreenState extends State<ReadingScreen>
    with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _scrollViewportKey = GlobalKey();
  late PageController _pageController;
  // سورة واحدة فقط، مقسمة إلى كتل صغيرة تُبنى عند ظهورها.
  final Map<int, List<Verse>> _versesBySurah = {};
  List<_Block> _blocks = const [];
  int _anchorBlock = 0;
  Key _centerKey = UniqueKey();
  final Map<String, double> _pageFontCache = {};

  late Surah _currentSurah;
  late int _currentAyah;
  late int _currentPage;
  int? _currentVerseId;
  bool _positionUpdateQueued = false;
  bool _preservingPosition = false;
  final Map<int, Future<List<PageLine>>> _pageCache = {};

  bool get _isMushaf =>
      widget.readingMode == ReadingMode.mushaf && widget.riwaya.hasPages;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _currentSurah = widget.initialSurah;
    _currentAyah = widget.startAyah;
    _currentPage = widget.currentPage;
    _currentVerseId = widget.startVerseId;
    _pageController = PageController(initialPage: widget.currentPage - 1);
    _indexVerses();
    _showSurah(_currentSurah.n, _currentAyah);
    _scrollController.addListener(_queuePositionUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _alignToVerse(_currentAyah);
    });
  }

  @override
  void didUpdateWidget(covariant ReadingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.riwaya.id != widget.riwaya.id ||
        oldWidget.allVerses.length != widget.allVerses.length) {
      _indexVerses();
      _showSurah(widget.initialSurah.n, widget.startAyah);
    }
    if (oldWidget.currentPage != widget.currentPage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients &&
            _pageController.page?.round() != widget.currentPage - 1) {
          _pageController.jumpToPage(widget.currentPage - 1);
        }
      });
    }
    if (oldWidget.pageLines != widget.pageLines) {
      _pageCache.remove(widget.currentPage);
    }
    if (oldWidget.fontSize != widget.fontSize && !_isMushaf) {
      _preservingPosition = true;
      final surah = _currentSurah.n;
      final ayah = _currentAyah;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToVerse(surah, ayah);
      });
    }
    if (oldWidget.readingMode != widget.readingMode && !_isMushaf) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToVerse(_currentSurah.n, _currentAyah);
      });
    }
    // المقارنة بالموضع الحالي لا بالقيمة السابقة، ليعمل «اذهب إلى العلامة» دائماً.
    if (widget.initialSurah.n != _currentSurah.n ||
        widget.startAyah != _currentAyah) {
      _currentSurah = widget.initialSurah;
      _currentAyah = widget.startAyah;
      _currentVerseId = widget.startVerseId;
      if (!_isMushaf) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToVerse(widget.initialSurah.n, widget.startAyah);
        });
      }
    }
  }

  void _indexVerses() {
    _versesBySurah.clear();
    for (final verse in widget.allVerses) {
      _versesBySurah.putIfAbsent(verse.surah, () => <Verse>[]).add(verse);
    }
  }

  /// كتلة لكل صفحة مصحف، أو لكل 8 آيات عند غياب الصفحات.
  void _showSurah(int number, int ayah) {
    final verses = _versesBySurah[number] ?? const <Verse>[];
    final groups = <List<Verse>>[];
    for (var i = 0; i < verses.length; i++) {
      final startsNew = i == 0 ||
          (widget.riwaya.hasPages
              ? verses[i].page != verses[i - 1].page
              : i % 8 == 0);
      if (startsNew) groups.add(<Verse>[]);
      groups.last.add(verses[i]);
    }
    _blocks = [
      for (final group in groups)
        _Block(
          surah: number,
          passage: assembleContinuousPassage(
            group,
            orthographicHafs: widget.riwaya.id == 'hafs',
          ),
        ),
    ];
    final index = _blocks.indexWhere(
      (block) => block.passage.verses.any((item) => item.verse.ayah == ayah),
    );
    _anchorBlock = index < 0 ? 0 : index;
    _centerKey = UniqueKey();
  }

  void _queuePositionUpdate() {
    if (_positionUpdateQueued || _preservingPosition || _isMushaf) return;
    _positionUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _positionUpdateQueued = false;
      if (mounted && !_preservingPosition && !_isMushaf) {
        _updatePositionFromViewport();
      }
    });
  }

  void _updatePositionFromViewport() {
    final viewport = _scrollViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy + 8;

    _Block? visibleBlock;
    RenderParagraph? paragraph;
    double paragraphY = 0;
    for (final candidate in _blocks) {
      final object = candidate.paragraphKey.currentContext?.findRenderObject();
      if (object is! RenderParagraph || !object.attached) continue;
      final top = object.localToGlobal(Offset.zero).dy;
      if (top + object.size.height >= viewportTop) {
        visibleBlock = candidate;
        paragraph = object;
        paragraphY = (viewportTop - top)
            .clamp(0.0, object.size.height)
            .toDouble();
        break;
      }
    }
    final currentBlock = visibleBlock;
    if (currentBlock == null || paragraph == null) return;
    final surah = widget.surahs
        .where((item) => item.n == currentBlock.surah)
        .firstOrNull;
    if (surah == null) return;

    final textPosition = paragraph.getPositionForOffset(
      Offset(paragraph.size.width - 1, paragraphY),
    );
    final range = currentBlock.passage.verseAtOffset(textPosition.offset);
    if (range == null) return;

    final page = widget.riwaya.hasPages ? range.verse.page : 1;
    final changed = _currentSurah.n != surah.n ||
        _currentAyah != range.verse.ayah ||
        _currentVerseId != range.verse.id ||
        _currentPage != page;
    if (!changed) return;

    setState(() {
      _currentSurah = surah;
      _currentAyah = range.verse.ayah;
      _currentVerseId = range.verse.id;
      _currentPage = page;
    });
    widget.progressStore.schedule(
      widget.riwaya.id,
      ReadingPosition(
        surah: surah.n,
        ayah: range.verse.ayah,
        page: page,
        verseId: range.verse.id,
      ),
    );
    widget.onPositionChanged(
      ReadingPosition(
        surah: surah.n,
        ayah: range.verse.ayah,
        page: page,
        verseId: range.verse.id,
      ),
    );
  }

  void _scrollToVerse(int surahNumber, int ayah) {
    if (!mounted || _isMushaf) return;
    _preservingPosition = true;
    setState(() => _showSurah(surahNumber, ayah));
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) => _alignToVerse(ayah));
  }

  /// الكتلة المطلوبة أعلى الشاشة؛ ننزل داخلها إلى بداية الآية.
  void _alignToVerse(int ayah) {
    if (!mounted) return;
    if (_scrollController.hasClients && _anchorBlock < _blocks.length) {
      final block = _blocks[_anchorBlock];
      final paragraph = block.paragraphKey.currentContext?.findRenderObject();
      final viewport = _scrollViewportKey.currentContext?.findRenderObject();
      final range = block.passage.verses
          .where((item) => item.verse.ayah == ayah)
          .firstOrNull;
      final first = block.passage.verses.first;
      final isSurahStart = _anchorBlock == 0 && identical(range, first);
      if (paragraph is RenderParagraph &&
          viewport is RenderBox &&
          range != null &&
          !isSurahStart) {
        final caret = paragraph.getOffsetForCaret(
          TextPosition(offset: range.textStart),
          Rect.zero,
        );
        final target = _scrollController.offset +
            paragraph.localToGlobal(Offset.zero).dy -
            viewport.localToGlobal(Offset.zero).dy +
            caret.dy -
            8;
        final position = _scrollController.position;
        _scrollController.jumpTo(
          target
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .toDouble(),
        );
      }
    }
    _preservingPosition = false;
  }

  TextStyle _quranStyle() => TextStyle(
        fontFamily: widget.fontAvailable ? widget.riwaya.font : null,
        fontSize: widget.fontSize,
        height: 2.05,
        color: widget.palette.text,
      );

  Future<void> _saveManualBookmark() async {
    final position = ReadingPosition(
      surah: _currentSurah.n,
      ayah: _currentAyah,
      page: widget.riwaya.hasPages ? _currentPage : 1,
      verseId: _currentVerseId,
    );
    await widget.progressStore.saveBookmark(widget.riwaya.id, position);
    widget.onBookmarkSaved(position);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(
          'حُفظ الموضع: ${_currentSurah.name} — آية ${toArabicDigits(position.ayah)}',
          style: const TextStyle(fontSize: 18),
        ),
      ),
    );
  }

  void _jumpToSurah(int number) {
    final surah = widget.surahs.where((item) => item.n == number).firstOrNull;
    if (surah == null) return;
    setState(() {
      _currentSurah = surah;
      _currentAyah = 1;
      _currentPage = widget.riwaya.hasPages ? surah.page : 1;
      _currentVerseId = _versesBySurah[number]?.firstOrNull?.id;
    });
    final position = ReadingPosition(
      surah: number,
      ayah: 1,
      page: _currentPage,
      verseId: _currentVerseId,
    );
    widget.progressStore.saveLastNow(
      widget.riwaya.id,
      position,
    );
    widget.onPositionChanged(position);
    _scrollToVerse(number, 1);
  }

  void _goToPage(int page) {
    if (!widget.riwaya.hasPages) return;
    _pageController.jumpToPage(page.clamp(1, widget.riwaya.pages).toInt() - 1);
  }

  Future<void> _showFontControls() async {
    final p = widget.palette;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      showDragHandle: false,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
          child: Row(
            children: [
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 88),
                    backgroundColor: p.primary,
                    foregroundColor: p.onPrimary,
                  ),
                  onPressed: () => widget.onFontSizeChanged(
                    (widget.fontSize - 4).clamp(22.0, 80.0).toDouble(),
                  ),
                  child: const Text('−', style: TextStyle(fontSize: 48)),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 88),
                    backgroundColor: p.primary,
                    foregroundColor: p.onPrimary,
                  ),
                  onPressed: () => widget.onFontSizeChanged(
                    (widget.fontSize + 4).clamp(22.0, 80.0).toDouble(),
                  ),
                  child: const Text('+', style: TextStyle(fontSize: 48)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<List<PageLine>> _linesForPage(int page) {
    if (page == widget.currentPage) return Future.value(widget.pageLines);
    return _pageCache.putIfAbsent(page, () => widget.loadPageLines(page));
  }

  double _pageFontSize(List<PageLine> lines, double maxWidth, double maxHeight) {
    if (lines.isEmpty) return 12;
    const lineHeight = 1.5;
    final cacheKey = '${lines.first.page}:${maxWidth.round()}x${maxHeight.round()}';
    final cached = _pageFontCache[cacheKey];
    if (cached != null) return cached;
    final scaler = OriginalTextScalerScope.maybeOf(context) ??
        MediaQuery.textScalerOf(context);
    var size =
        (maxHeight / lines.length / lineHeight).clamp(8.0, 56.0).toDouble();
    while (size > 1 && scaler.scale(size) * lineHeight * lines.length > maxHeight) {
      size *= 0.94;
    }
    bool fits(double candidate) {
      for (final line in lines) {
        final painter = TextPainter(
          text: TextSpan(text: line.text, style: _quranStyle().copyWith(fontSize: candidate)),
          textDirection: TextDirection.rtl,
          textScaler: scaler,
          maxLines: 1,
        )..layout(maxWidth: maxWidth);
        final overflow = painter.didExceedMaxLines || painter.width > maxWidth + 0.5;
        painter.dispose();
        if (overflow) return false;
      }
      return true;
    }

    var low = 1.0;
    var high = size;
    for (var iteration = 0; iteration < 14; iteration++) {
      final middle = (low + high) / 2;
      if (fits(middle)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    _pageFontCache[cacheKey] = low;
    return low;
  }

  Widget _buildMushafPage(int page) {
    return FutureBuilder<List<PageLine>>(
      future: _linesForPage(page),
      builder: (context, snapshot) {
        if (!snapshot.hasData && snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final lines = snapshot.data ?? const <PageLine>[];
        if (lines.isEmpty) {
          return Center(
            child: Text('لا توجد بيانات لهذه الصفحة.', style: TextStyle(fontSize: 20, color: widget.palette.text)),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            const horizontalPadding = 12.0;
            const verticalPadding = 16.0;
            final availableWidth = (constraints.maxWidth - horizontalPadding * 2 - 20)
                .clamp(1.0, double.infinity)
                .toDouble();
            final availableHeight = (constraints.maxHeight - verticalPadding * 2 - 24)
                .clamp(1.0, double.infinity)
                .toDouble();
            final fontSize = _pageFontSize(lines, availableWidth, availableHeight);
            final media = MediaQuery.of(context);
            final originalScaler = OriginalTextScalerScope.maybeOf(context) ?? media.textScaler;
            final scaledLineHeight = originalScaler.scale(fontSize) * 1.5;

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: verticalPadding),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                color: widget.palette.surface,
                child: MediaQuery(
                  data: media.copyWith(textScaler: originalScaler),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final line in lines)
                        SizedBox(
                          height: scaledLineHeight,
                          child: Text(
                            line.text,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            textAlign: TextAlign.justify,
                            textDirection: TextDirection.rtl,
                            style: _quranStyle().copyWith(fontSize: fontSize, height: 1.5),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildContinuousView() {
    final quranFont = widget.fontAvailable ? widget.riwaya.font : null;
    final media = MediaQuery.of(context);
    final originalScaler = OriginalTextScalerScope.maybeOf(context) ?? media.textScaler;

    return MediaQuery(
      data: media.copyWith(textScaler: originalScaler),
      child: CustomScrollView(
        key: _scrollViewportKey,
        controller: _scrollController,
        center: _centerKey,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) =>
                    _buildBlock(_anchorBlock - 1 - index, quranFont),
                childCount: _anchorBlock,
              ),
            ),
          ),
          SliverPadding(
            key: _centerKey,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) =>
                    _buildBlock(_anchorBlock + index, quranFont),
                childCount: _blocks.length - _anchorBlock,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBlock(int index, String? quranFont) {
    final block = _blocks[index];
    final surah = widget.surahs.where((item) => item.n == block.surah).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (index == 0 && surah != null) ...[
          Padding(
            padding: const EdgeInsets.only(top: 18, bottom: 8),
            child: Text(
              surah.name,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: quranFont,
                fontSize: (widget.fontSize * 0.72).clamp(18.0, 52.0).toDouble(),
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: widget.palette.primary,
              ),
            ),
          ),
          if (surah.hasBasmala)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                surah.basmala!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: quranFont,
                  fontSize: (widget.fontSize * 0.86).clamp(20.0, 62.0).toDouble(),
                  height: 1.55,
                  color: widget.palette.primary,
                ),
              ),
            ),
        ],
        Text.rich(
          TextSpan(text: block.passage.text, style: _quranStyle()),
          key: block.paragraphKey,
          textAlign: TextAlign.justify,
          textDirection: TextDirection.rtl,
          softWrap: true,
        ),
        if (index == _blocks.length - 1 &&
            nextSurahNumber(block.surah) != null)
          Padding(
            padding: const EdgeInsets.only(top: 24, bottom: 8),
            child: FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(72),
                backgroundColor: widget.palette.primary,
                foregroundColor: widget.palette.onPrimary,
              ),
              onPressed: () => _jumpToSurah(block.surah + 1),
              child: const Text('السورة التالية', style: TextStyle(fontSize: 22)),
            ),
          ),
      ],
    );
  }

  Widget _bottomAction({
    required String label,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    final p = widget.palette;
    final color = onTap == null
        ? p.secondaryText.withValues(alpha: 0.45)
        : p.text;
    return Expanded(
      child: SizedBox(
        height: 64,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          label: label,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 28, color: color),
                  const SizedBox(height: 1),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(fontSize: 16, height: 1.0, color: color),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      widget.progressStore.flush();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.removeListener(_queuePositionUpdate);
    _scrollController.dispose();
    _pageController.dispose();
    widget.progressStore.flush();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final quranFont = widget.fontAvailable ? widget.riwaya.font : null;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 72,
          title: widget.readingMode == ReadingMode.mushaf && widget.riwaya.hasPages
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_currentSurah.name, style: TextStyle(fontFamily: quranFont, fontSize: 22, height: 1.1)),
                    Text('صفحة ${toArabicDigits(_currentPage)}', style: const TextStyle(fontSize: 14, height: 1.0)),
                  ],
                )
              : Text(
                  _currentSurah.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: quranFont, fontSize: 23),
                ),
          actions: [
            IconButton(
              tooltip: widget.bookmark == null ? 'لا توجد علامة محفوظة' : 'اذهب إلى العلامة المحفوظة',
              constraints: const BoxConstraints(minWidth: 56, minHeight: 56),
              iconSize: 28,
              onPressed: widget.bookmark == null ? null : widget.onGoToBookmark,
              icon: const Icon(Icons.bookmark_outline),
            ),
            IconButton(
              tooltip: 'الإعدادات',
              constraints: const BoxConstraints(minWidth: 56, minHeight: 56),
              iconSize: 28,
              onPressed: widget.onOpenSettings,
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        body: !widget.fontAvailable
            ? MissingFontNotice(
                riwaya: widget.riwaya,
                palette: p,
                onOpenSettings: widget.onOpenSettings,
              )
            : _isMushaf
                ? PageView.builder(
                    controller: _pageController,
                    itemCount: widget.riwaya.pages,
                    onPageChanged: (index) {
                      _currentPage = index + 1;
                      widget.onPageChanged(_currentPage);
                    },
                    itemBuilder: (context, index) => _buildMushafPage(index + 1),
                  )
                : _buildContinuousView(),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Container(
            decoration: BoxDecoration(
              color: p.surface,
              border: Border(
                top: BorderSide(color: p.border.withValues(alpha: 0.55)),
              ),
            ),
            child: Row(
              children: [
                _bottomAction(
                  label: 'السابق',
                  icon: Icons.chevron_right,
                  onTap: _isMushaf
                      ? (_currentPage > 1 ? () => _goToPage(_currentPage - 1) : null)
                      : (nextSurahNumber(_currentSurah.n, forward: false) == null
                          ? null
                          : () => _jumpToSurah(_currentSurah.n - 1)),
                ),
                _bottomAction(label: 'الفهرس', icon: Icons.list_alt, onTap: widget.onOpenIndex),
                _bottomAction(
                  label: 'الخط',
                  icon: Icons.text_fields,
                  onTap: _isMushaf ? null : _showFontControls,
                ),
                _bottomAction(label: 'حفظ', icon: Icons.bookmark_add_outlined, onTap: _saveManualBookmark),
                _bottomAction(
                  label: 'التالي',
                  icon: Icons.chevron_left,
                  onTap: _isMushaf
                      ? (_currentPage < widget.riwaya.pages ? () => _goToPage(_currentPage + 1) : null)
                      : (nextSurahNumber(_currentSurah.n) == null
                          ? null
                          : () => _jumpToSurah(_currentSurah.n + 1)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Block {
  _Block({required this.surah, required this.passage});

  final int surah;
  final ContinuousPassage passage;
  final GlobalKey paragraphKey = GlobalKey();
}
