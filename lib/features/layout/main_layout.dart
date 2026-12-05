import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:aetheria/core/providers/library_provider.dart';
import 'package:aetheria/core/providers/audio_player_provider.dart';
import 'package:aetheria/core/providers/ui_theme_provider.dart';
import 'package:aetheria/core/providers/sync_provider.dart';
import 'package:aetheria/core/widgets/aether_button.dart';
import 'package:aetheria/core/widgets/aether_dialog.dart';
import 'package:aetheria/core/widgets/aether_empty_state.dart';
import 'package:aetheria/core/widgets/aether_toast.dart';
import 'package:aetheria/features/sidebar/ui/sidebar.dart';
import 'package:aetheria/features/library/ui/main_content.dart';
import 'package:aetheria/features/library/ui/song_table.dart';
import 'package:aetheria/features/player/ui/play_bar.dart';
import 'package:aetheria/features/player/ui/detail_pane.dart';
import 'package:aetheria/features/layout/mobile/mobile_actions.dart';
import 'package:aetheria/features/layout/mobile_layout.dart';

class MainLayout extends StatefulWidget {
  const MainLayout({super.key});

  @override
  State<MainLayout> createState() => _MainLayoutState();
}

class _MainLayoutState extends State<MainLayout>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _desktopDesignWidth = 1280;

  late AnimationController _drawerController;
  late Animation<Offset> _drawerSlide;
  late Animation<double> _scrimFade;
  late final Widget _desktopContent;
  bool _hasOpenedDetail = false;
  final SongTableController _songTableController = SongTableController();
  String? _handledSyncRequestId;
  bool _imeDismissedInBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _drawerController = AnimationController(
      duration: AetherMotion.panel,
      reverseDuration: AetherMotion.exit(AetherMotion.panel),
      vsync: this,
    );
    _desktopContent = MainContent(songTableController: _songTableController);
    _drawerSlide = Tween<Offset>(
      begin: const Offset(1, 0),
      end: Offset.zero,
    ).animate(_drawerController);
    _scrimFade = _drawerController;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final libraryProvider = context.read<LibraryProvider>();
      await libraryProvider.loadLibrary();
      if (!mounted) {
        return;
      }
      await context.read<SyncProvider>().start(libraryProvider);
      if (!mounted) {
        return;
      }
      final audioProvider = context.read<AudioPlayerProvider>();
      final wasDetailOpen = audioProvider.isDetailOpen;
      await audioProvider.restorePlaybackState(
        libraryProvider.songs,
        libraryProvider.libraryPath,
      );
      if (!mounted) {
        return;
      }
      if (!wasDetailOpen &&
          audioProvider.isDetailOpen &&
          audioProvider.activeSong != null) {
        final isMobile = MediaQuery.sizeOf(context).width < 768;
        if (isMobile) {
          mobileOpenSongDetail(
            context,
            audioProvider.activeSong!,
            audioProvider,
          );
        } else {
          _hasOpenedDetail = true;
          _drawerController.value = 1;
        }
      }
      libraryProvider.backfillLoudness();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _drawerController.dispose();
    super.dispose();
  }

  Future<void> _flushSessionPersistence() async {
    if (!mounted) return;
    final libraryProvider = context.read<LibraryProvider>();
    final audioProvider = context.read<AudioPlayerProvider>();
    await Future.wait([
      _songTableController.flushScrollPersistence(),
      libraryProvider.flushPendingPersistence(),
      audioProvider.flushPendingPersistence(),
    ]);
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _flushSessionPersistence().timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {},
    );
    return AppExitResponse.exit;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_flushSessionPersistence());
      if (state != AppLifecycleState.detached) {
        _dismissKeyboard();
        _imeDismissedInBackground = true;
      }
    } else if (state == AppLifecycleState.resumed &&
        _imeDismissedInBackground) {
      _imeDismissedInBackground = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _dismissKeyboard();
        }
      });
    }
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
  }

  Future<void> _revealPlayingSong() async {
    final audioProvider = context.read<AudioPlayerProvider>();
    final playingSong = audioProvider.playingSong;
    if (playingSong == null) {
      return;
    }

    _dismissKeyboard();
    if (audioProvider.isDetailOpen) {
      audioProvider.setDetailOpen(false);
    }

    final revealed = await _songTableController.revealSong(playingSong.id);
    if (!mounted || revealed) {
      return;
    }

    showAetherToast(
      context,
      message: '当前歌曲不在这个歌单或筛选结果中',
      kind: AetherToastKind.info,
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isMobile = media.size.width < 768;
    final loadingEmptyLibrary = context.select<LibraryProvider, bool>(
      (library) => library.isLoading && library.songs.isEmpty,
    );
    final audioProvider = context.read<AudioPlayerProvider>();
    final isDetailOpen = context.select<AudioPlayerProvider, bool>(
      (provider) => provider.isDetailOpen,
    );
    context.watch<UIThemeProvider>();
    final incomingRequest = context.select<SyncProvider, IncomingSyncRequest?>(
      (sync) => sync.incomingRequest,
    );
    final cfg = context.tokens;

    if (incomingRequest != null &&
        incomingRequest.id != _handledSyncRequestId) {
      _handledSyncRequestId = incomingRequest.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showIncomingSyncDialog(incomingRequest);
        }
      });
    }

    // Keep drawer motion in sync with reduced-motion preference.
    _drawerController.duration = AetherMotion.duration(
      context,
      AetherMotion.panel,
    );
    _drawerController.reverseDuration = AetherMotion.exitOf(
      context,
      AetherMotion.panel,
    );

    if (isDetailOpen) {
      _hasOpenedDetail = true;
      if (_drawerController.status != AnimationStatus.forward &&
          _drawerController.status != AnimationStatus.completed) {
        if (AetherMotion.reduce(context)) {
          _drawerController.value = 1;
        } else {
          // The controller stores the visible progress. Each new request
          // eases from that position, including a reversal midway through a
          // close. Reversing an ease-out CurvedAnimation starts nearly still.
          _drawerController.animateTo(
            1,
            duration:
                _drawerController.duration! * (1 - _drawerController.value),
            curve: AetherMotion.outQuart,
          );
        }
      }
    } else {
      if (_drawerController.status != AnimationStatus.reverse &&
          _drawerController.status != AnimationStatus.dismissed) {
        if (AetherMotion.reduce(context)) {
          _drawerController.value = 0;
        } else {
          _drawerController.animateBack(
            0,
            duration:
                _drawerController.reverseDuration! * _drawerController.value,
            curve: AetherMotion.out,
          );
        }
      }
    }

    if (loadingEmptyLibrary) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Container(
          decoration: BoxDecoration(gradient: cfg.bgApp),
          child: const AetherLoading(message: '加载音乐库…'),
        ),
      );
    }

    if (isMobile) {
      return Container(
        decoration: BoxDecoration(gradient: cfg.bgApp),
        child: const MobileLayout(),
      );
    }

    return Container(
      decoration: BoxDecoration(gradient: cfg.bgApp),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: _buildDesktopBody(audioProvider, cfg),
      ),
    );
  }

  Widget _buildDesktopShell(
    BuildContext context,
    AudioPlayerProvider audioProvider,
    AppThemeConfig cfg,
  ) {
    final size = MediaQuery.sizeOf(context);
    final themeProvider = context.read<UIThemeProvider>();
    final contentWidth = math.max(
      UIThemeProvider.minDetailDrawerWidth,
      size.width - 232,
    );
    final maxDrawerWidth = math.max(
      UIThemeProvider.minDetailDrawerWidth,
      math.min(UIThemeProvider.maxDetailDrawerWidth, contentWidth - 48),
    );
    final drawerWidth = themeProvider.detailDrawerWidth
        .clamp(UIThemeProvider.minDetailDrawerWidth, maxDrawerWidth)
        .toDouble();
    // Large ambient glows force expensive off-screen blur every frame while
    // the drawer is animating on Linux. Hide them during the transition and
    // drop them entirely on Linux where the GPU cost is most noticeable.
    final showAmbientGlow =
        !Platform.isLinux &&
        _drawerController.status == AnimationStatus.dismissed;

    return Stack(
      children: [
        if (showAmbientGlow)
          Positioned(
            top: size.height * 0.1,
            left: size.width * 0.2,
            child: AmbientGlow(color: cfg.accent, opacity: cfg.ambientOpacity),
          ),
        if (showAmbientGlow)
          Positioned(
            bottom: size.height * 0.2,
            right: size.width * 0.15,
            child: AmbientGlow(
              color: cfg.accentHover,
              opacity: cfg.ambientOpacity,
            ),
          ),
        Column(
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Sidebar(width: 232),
                  Expanded(
                    child: Stack(
                      children: [
                        RepaintBoundary(
                          child: ExcludeFocus(
                            excluding: audioProvider.isDetailOpen,
                            child: _desktopContent,
                          ),
                        ),
                        Positioned.fill(
                          child: AnimatedBuilder(
                            animation: _drawerController,
                            child: _hasOpenedDetail
                                ? IgnorePointer(
                                    // Release the list as soon as close is
                                    // requested, so another row can reopen the
                                    // drawer before its exit finishes.
                                    ignoring: !audioProvider.isDetailOpen,
                                    child: ExcludeFocus(
                                      excluding: !audioProvider.isDetailOpen,
                                      child: Stack(
                                        children: [
                                          Positioned.fill(
                                            child: FadeTransition(
                                              opacity: _scrimFade,
                                              child: ModalBarrier(
                                                color: cfg.scrim.withValues(
                                                  alpha: 0.28,
                                                ),
                                                onDismiss: () {
                                                  _dismissKeyboard();
                                                  audioProvider.setDetailOpen(
                                                    false,
                                                  );
                                                },
                                              ),
                                            ),
                                          ),
                                          Positioned(
                                            right: 0,
                                            top: 0,
                                            bottom: 0,
                                            width: drawerWidth,
                                            child: SlideTransition(
                                              position: _drawerSlide,
                                              child: Stack(
                                                children: [
                                                  const Positioned.fill(
                                                    child: RepaintBoundary(
                                                      child: DetailPane(),
                                                    ),
                                                  ),
                                                  Positioned(
                                                    left: 0,
                                                    top: 0,
                                                    bottom: 0,
                                                    width: 10,
                                                    child:
                                                        _DetailDrawerResizeHandle(
                                                          width: drawerWidth,
                                                          minWidth:
                                                              UIThemeProvider
                                                                  .minDetailDrawerWidth,
                                                          maxWidth:
                                                              maxDrawerWidth,
                                                          onChanged: (next) {
                                                            unawaited(
                                                              themeProvider
                                                                  .setDetailDrawerWidth(
                                                                    next,
                                                                    persist:
                                                                        false,
                                                                  ),
                                                            );
                                                          },
                                                          onEnd: (next) {
                                                            unawaited(
                                                              themeProvider
                                                                  .setDetailDrawerWidth(
                                                                    next,
                                                                    persist:
                                                                        true,
                                                                  ),
                                                            );
                                                          },
                                                          onReset: () {
                                                            unawaited(
                                                              themeProvider
                                                                  .setDetailDrawerWidth(
                                                                    UIThemeProvider
                                                                        .defaultDetailDrawerWidth,
                                                                    persist:
                                                                        true,
                                                                  ),
                                                            );
                                                          },
                                                        ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                            builder: (context, child) => Visibility(
                              visible: !_drawerController.isDismissed,
                              maintainState: true,
                              child: child!,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            PlayBar(height: 80, onPlayingSongLongPress: _revealPlayingSong),
          ],
        ),
      ],
    );
  }

  Widget _buildDesktopBody(
    AudioPlayerProvider audioProvider,
    AppThemeConfig cfg,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final media = MediaQuery.of(context);

        if (width >= _desktopDesignWidth || width <= 0 || height <= 0) {
          return _buildDesktopShell(context, audioProvider, cfg);
        }

        final scale = width / _desktopDesignWidth;
        final designHeight = height / scale;

        return SizedBox(
          width: width,
          height: height,
          child: ClipRect(
            child: FittedBox(
              fit: BoxFit.fitWidth,
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: _desktopDesignWidth,
                height: designHeight,
                child: MediaQuery(
                  data: media.copyWith(
                    size: Size(_desktopDesignWidth, designHeight),
                    textScaler: media.textScaler.clamp(
                      minScaleFactor: 0.9,
                      maxScaleFactor: 1.1,
                    ),
                  ),
                  child: Builder(
                    builder: (scaledContext) =>
                        _buildDesktopShell(scaledContext, audioProvider, cfg),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showIncomingSyncDialog(IncomingSyncRequest request) async {
    final syncProvider = context.read<SyncProvider>();
    final approved = await showAetherDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final tokens = ctx.tokens;
        return AetherDialog(
          title: '同步请求',
          content: Text(
            '${request.deviceName} 请求从本设备同步音乐库。\n\n'
            '同意后，对方会拉取本机曲库数据和 files 文件夹内容。主题、悬浮歌词、音频处理等本机设置不会同步。',
            style: AetherType.bodyStyle(tokens.textSecondary),
          ),
          actions: [
            AetherButton.ghost(
              label: '拒绝',
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            AetherButton.primary(
              label: '同意同步',
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        );
      },
    );

    if (!mounted) {
      return;
    }
    if (approved == true) {
      await syncProvider.approveIncomingRequest(request.id);
    } else {
      await syncProvider.denyIncomingRequest(request.id);
    }
  }
}

class _DetailDrawerResizeHandle extends StatefulWidget {
  const _DetailDrawerResizeHandle({
    required this.width,
    required this.minWidth,
    required this.maxWidth,
    required this.onChanged,
    required this.onEnd,
    required this.onReset,
  });

  final double width;
  final double minWidth;
  final double maxWidth;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onEnd;
  final VoidCallback onReset;

  @override
  State<_DetailDrawerResizeHandle> createState() =>
      _DetailDrawerResizeHandleState();
}

class _DetailDrawerResizeHandleState extends State<_DetailDrawerResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;
  double _dragWidth = UIThemeProvider.defaultDetailDrawerWidth;

  void _finishDrag() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    widget.onEnd(_dragWidth);
  }

  @override
  Widget build(BuildContext context) {
    final cfg = context.tokens;
    final active = _hovered || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: const ValueKey('detail-drawer-resize-handle'),
        behavior: HitTestBehavior.translucent,
        onDoubleTap: widget.onReset,
        onHorizontalDragStart: (_) {
          _dragWidth = widget.width;
          setState(() => _dragging = true);
        },
        onHorizontalDragUpdate: (details) {
          final next = (_dragWidth - details.delta.dx)
              .clamp(widget.minWidth, widget.maxWidth)
              .toDouble();
          if ((next - _dragWidth).abs() >= 0.5) {
            _dragWidth = next;
            widget.onChanged(next);
          }
        },
        onHorizontalDragEnd: (_) => _finishDrag(),
        onHorizontalDragCancel: _finishDrag,
        child: Tooltip(
          message: '左右拖动调整宽度 · 双击恢复默认',
          waitDuration: const Duration(milliseconds: 600),
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: AetherMotion.duration(context, AetherMotion.fast),
              curve: AetherMotion.out,
              width: active ? 3 : 1,
              color: active
                  ? cfg.accent.withValues(alpha: _dragging ? 0.9 : 0.65)
                  : Colors.transparent,
              child: active
                  ? Center(
                      child: Container(
                        width: 3,
                        height: 36,
                        decoration: BoxDecoration(
                          color: cfg.accent,
                          borderRadius: BorderRadius.circular(AetherRadius.full),
                        ),
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class AmbientGlow extends StatelessWidget {
  final Color color;
  final double opacity;
  const AmbientGlow({super.key, required this.color, this.opacity = 0.12});

  @override
  Widget build(BuildContext context) {
    final glow = color.withValues(alpha: opacity);
    return IgnorePointer(
      child: Container(
        width: 450,
        height: 450,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: glow,
          boxShadow: [
            BoxShadow(color: glow, blurRadius: 120, spreadRadius: 60),
          ],
        ),
      ),
    );
  }
}
