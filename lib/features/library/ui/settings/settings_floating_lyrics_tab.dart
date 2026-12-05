import 'dart:io';

import 'package:flutter/material.dart';
import 'package:aetheria/core/providers/ui_theme_provider.dart';
import 'package:aetheria/core/providers/floating_lyrics_provider.dart';
import 'package:aetheria/core/widgets/aether_button.dart';
import 'package:aetheria/core/widgets/aether_choice_group.dart';
import 'package:aetheria/core/widgets/aether_section.dart';
import 'package:aetheria/core/widgets/aether_switch.dart';
import 'package:aetheria/features/library/ui/settings/settings_shared_widgets.dart';
import 'package:aetheria/services/native_audio_helper.dart';

class SettingsFloatingLyricsTab extends StatelessWidget {
  const SettingsFloatingLyricsTab({
    super.key,
    required this.cfg,
    required this.provider,
    required this.isDesktop,
  });

  final AppThemeConfig cfg;
  final FloatingLyricsProvider provider;
  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    final maxWindowWidth = isDesktop ? 1800.0 : 1080.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AetherSectionHeader(title: isDesktop ? '电脑桌面歌词' : '安卓悬浮歌词'),
        AetherSwitchTile(
          title: provider.enabled ? '已显示悬浮歌词' : '显示悬浮歌词',
          subtitle: isDesktop
              ? '开启后会显示独立透明歌词窗口，支持拖动、置顶和锁定穿透。'
              : '开启后会通过系统悬浮窗显示当前播放歌词，需要授予悬浮窗权限。',
          value: provider.enabled,
          onChanged: provider.setEnabled,
        ),
        if (Platform.isLinux)
          FutureBuilder<Map<String, dynamic>>(
            future: NativeAudioHelper.desktopWindowInfo,
            builder: (context, snapshot) {
              final backend = snapshot.data?['backend'];
              if (backend == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: AetherSpace.sm),
                child: Text(
                  backend == 'wayland'
                      ? (snapshot.data?['layerShell'] == true)
                            ? '当前为原生 Wayland：支持无边框、置顶、拖动和锁定穿透。拖动边缘可调整大小；关闭置顶后歌词显示在应用窗口下方。'
                            : '当前桌面未提供 Wayland 图层协议，固定位置和置顶受限。可使用 GDK_BACKEND=x11 启动兼容模式。'
                      : '当前为 X11 / XWayland 兼容模式。未锁定时可拖动歌词，拖动边缘可调整窗口大小。',
                  style: AetherType.captionStyle(cfg.textSecondary),
                ),
              );
            },
          ),
        if (Platform.isAndroid) ...[
          const SizedBox(height: AetherSpace.md),
          FutureBuilder<bool>(
            future: NativeAudioHelper.canDrawOverlays(),
            builder: (context, snapshot) {
              final allowed = snapshot.data ?? false;
              return AetherButton.secondary(
                label: allowed ? '悬浮窗权限已授权' : '授予悬浮窗权限',
                icon: allowed ? Icons.verified_outlined : Icons.open_in_new,
                size: AetherButtonSize.sm,
                onPressed: allowed
                    ? null
                    : () => NativeAudioHelper.requestOverlayPermission(),
              );
            },
          ),
          const AetherDivider(),
          const AetherSectionHeader(title: 'SuperLyric 扩展'),
          AetherSwitchTile(
            title: provider.superLyricEnabled
                ? '已向 SuperLyric 发送歌词'
                : '发送歌词到 SuperLyric',
            subtitle:
                '这是独立的可选输出，不会替代应用内歌词或安卓悬浮歌词。'
                '设备需要安装并启用 SuperLyric 模块；不可用时不会影响正常播放。',
            value: provider.superLyricEnabled,
            onChanged: provider.setSuperLyricEnabled,
          ),
        ],
        const AetherDivider(),
        const AetherSectionHeader(title: '窗口行为'),
        AetherSwitchTile(
          title: provider.locked ? '已锁定并穿透鼠标' : '锁定歌词窗口',
          subtitle: provider.locked
              ? '锁定后歌词不会挡住鼠标点击。'
              : '关闭锁定时可以拖动窗口；打开锁定后可正常点击背后的应用。',
          value: provider.locked,
          onChanged: provider.setLocked,
        ),
        if (isDesktop)
          AetherSwitchTile(
            title: '保持置顶',
            value: provider.alwaysOnTop,
            onChanged: provider.setAlwaysOnTop,
          ),
        SettingsSliderRow(
          cfg: cfg,
          label: '暂停时透明度',
          valueText: '${(provider.pauseOpacity * 100).round()}%',
          value: provider.pauseOpacity,
          min: 0,
          max: 1,
          divisions: 100,
          onChanged: provider.setPauseOpacity,
        ),
        const SizedBox(height: AetherSpace.sm),
        AetherChoiceGroup<FloatingLyricAlign>(
          value: provider.align,
          onChanged: provider.setAlign,
          options: const [
            AetherChoiceOption(value: FloatingLyricAlign.left, label: '左对齐'),
            AetherChoiceOption(value: FloatingLyricAlign.center, label: '居中'),
            AetherChoiceOption(value: FloatingLyricAlign.right, label: '右对齐'),
          ],
        ),
        const AetherDivider(),
        const AetherSectionHeader(title: '歌词样式'),
        SettingsSliderRow(
          cfg: cfg,
          label: '窗口宽度',
          valueText: '${provider.windowWidth.round()} px',
          value: provider.windowWidth.clamp(120, maxWindowWidth).toDouble(),
          min: 120,
          max: maxWindowWidth,
          divisions: isDesktop ? 168 : 96,
          onChanged: provider.setWindowWidth,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '窗口高度',
          valueText: '${provider.windowHeight.round()} px',
          value: provider.windowHeight
              .clamp(36, FloatingLyricsProvider.maxWindowHeight)
              .toDouble(),
          min: 36,
          max: FloatingLyricsProvider.maxWindowHeight,
          divisions: 171,
          onChanged: provider.setWindowHeight,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '字体大小',
          valueText: '${provider.fontSize.round()} px',
          value: provider.fontSize,
          min: 8,
          max: 72,
          divisions: 64,
          onChanged: provider.setFontSize,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '歌词间距',
          valueText: '${provider.lineGap.round()} px',
          value: provider.lineGap,
          min: 0,
          max: 32,
          divisions: 32,
          onChanged: provider.setLineGap,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '上方旧歌词',
          valueText: '${provider.previousLineCount} 行',
          value: provider.previousLineCount.toDouble(),
          min: FloatingLyricsProvider.minPreviousLineCount.toDouble(),
          max: FloatingLyricsProvider.maxPreviousLineCount.toDouble(),
          divisions:
              FloatingLyricsProvider.maxPreviousLineCount -
              FloatingLyricsProvider.minPreviousLineCount,
          onChanged: (v) => provider.setPreviousLineCount(v.round()),
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '下方新歌词',
          valueText: '${provider.effectiveNextLineCount} 行',
          value: provider.effectiveNextLineCount.toDouble(),
          min: FloatingLyricsProvider.minNextLineCount.toDouble(),
          max: FloatingLyricsProvider.maxNextLineCount.toDouble(),
          divisions:
              FloatingLyricsProvider.maxNextLineCount -
              FloatingLyricsProvider.minNextLineCount,
          onChanged: (v) => provider.setNextLineCount(v.round()),
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '刷新帧率',
          valueText: '${provider.refreshFps} fps',
          value: provider.refreshFps.toDouble(),
          min: 10,
          max: 60,
          divisions: 10,
          onChanged: provider.setRefreshFps,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '透明度',
          valueText: '${(provider.opacity * 100).round()}%',
          value: provider.opacity,
          min: 0.2,
          max: 1.0,
          divisions: 16,
          onChanged: provider.setOpacity,
        ),
        SettingsSliderRow(
          cfg: cfg,
          label: '背景衬底',
          valueText: provider.backdropOpacity <= 0.001
              ? '关闭'
              : '${(provider.backdropOpacity * 100).round()}%',
          value: provider.backdropOpacity,
          min: 0.0,
          max: 0.85,
          divisions: 17,
          onChanged: provider.setBackdropOpacity,
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: AetherSpace.sm),
          child: Text(
            '浅色文字在纯白或复杂画面上对比度偏低；调高背景衬底或切换为精细描边可显著提升可读性。',
            style: AetherType.captionStyle(cfg.textSecondary),
          ),
        ),
        AetherSwitchTile(
          title: '当前行加粗',
          value: provider.boldCurrentLine,
          onChanged: provider.setBoldCurrentLine,
        ),
        AetherSwitchTile(
          title: '当前行轻微放大',
          value: provider.zoomCurrentLine,
          onChanged: provider.setZoomCurrentLine,
        ),
        AetherSwitchTile(
          title: '文字阴影 / 描边',
          subtitle: '阴影与描边仅绘制在字形外部并随副行透明度衰减，不会吞没字体原色。',
          value: provider.textShadowEnabled,
          onChanged: provider.setTextShadowEnabled,
        ),
        if (provider.textShadowEnabled) ...[
          const SizedBox(height: AetherSpace.xs),
          AetherChoiceGroup<FloatingLyricShadowStyle>(
            value: provider.shadowStyle,
            onChanged: provider.setShadowStyle,
            options: const [
              AetherChoiceOption(
                value: FloatingLyricShadowStyle.soft,
                label: '柔和阴影',
              ),
              AetherChoiceOption(
                value: FloatingLyricShadowStyle.outline,
                label: '精细描边',
              ),
              AetherChoiceOption(
                value: FloatingLyricShadowStyle.outlineShadow,
                label: '描边+阴影',
              ),
            ],
          ),
          const SizedBox(height: AetherSpace.xs),
        ],
        AetherSwitchTile(
          title: '显示翻译歌词',
          value: provider.showTranslation,
          onChanged: provider.setShowTranslation,
        ),
        const SizedBox(height: AetherSpace.md),
        Wrap(
          spacing: AetherSpace.lg,
          runSpacing: AetherSpace.lg,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SettingsColorGroup(
              cfg: cfg,
              label: '未播放',
              selected: provider.unplayedColor,
              colors: AetherLyricPalettes.unplayed,
              onChanged: provider.setUnplayedColor,
              onPreview: (color) => provider.previewColors(unplayed: color),
            ),
            SettingsColorGroup(
              cfg: cfg,
              label: '已播放',
              selected: provider.playedColor,
              colors: AetherLyricPalettes.played,
              onChanged: provider.setPlayedColor,
              onPreview: (color) => provider.previewColors(played: color),
            ),
            SettingsColorGroup(
              cfg: cfg,
              label: '阴影',
              selected: provider.shadowColor,
              colors: AetherLyricPalettes.shadow,
              onChanged: provider.setShadowColor,
              onPreview: (color) => provider.previewColors(shadow: color),
            ),
          ],
        ),
        const SizedBox(height: AetherSpace.xl),
        SettingsFloatingLyricPreview(cfg: cfg, provider: provider),
        const SizedBox(height: AetherSpace.lg),
        Wrap(
          spacing: AetherSpace.lg - 2,
          runSpacing: AetherSpace.lg - 2,
          children: [
            AetherButton.secondary(
              label: '重置样式',
              icon: Icons.restart_alt,
              size: AetherButtonSize.sm,
              onPressed: provider.resetStyle,
            ),
            if (isDesktop)
              AetherButton.secondary(
                label: '重置窗口位置',
                icon: Icons.center_focus_strong,
                size: AetherButtonSize.sm,
                onPressed: provider.resetWindowBounds,
              ),
          ],
        ),
      ],
    );
  }
}
