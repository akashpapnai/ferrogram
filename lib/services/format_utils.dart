import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class FormatUtils {
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    double value = bytes / 1024.0;
    int unitIndex = 0;
    while (value >= 1024 && unitIndex < units.length - 1) {
      value /= 1024.0;
      unitIndex++;
    }
    return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unitIndex]}';
  }

  static String formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond <= 0 || !bytesPerSecond.isFinite || bytesPerSecond > 1e15) {
      return '';
    }
    return '${formatBytes(bytesPerSecond.round())}/s';
  }

  static String formatEta(int remainingBytes, double bytesPerSecond) {
    if (remainingBytes <= 0 || bytesPerSecond <= 1 || !bytesPerSecond.isFinite) {
      return '';
    }
    final seconds = (remainingBytes / bytesPerSecond).ceil();
    if (seconds < 60) return '~${seconds}s left';
    final minutes = seconds ~/ 60;
    final remSec = seconds % 60;
    if (minutes < 60) return '~${minutes}m ${remSec}s left';
    final hours = minutes ~/ 60;
    final remMin = minutes % 60;
    return '~${hours}h ${remMin}m left';
  }

  static String formatDate(DateTime date) {
    final local = date.toLocal();
    final now = DateTime.now();
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return 'Today, ${DateFormat.Hm().format(local)}';
    }
    if (local.year == now.year) {
      return DateFormat('MMM d, HH:mm').format(local);
    }
    return DateFormat('MMM d, y').format(local);
  }

  static bool _isWordDoc(String? mimeType, String? fileName) {
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();
    return name.endsWith('.docx') ||
        name.endsWith('.doc') ||
        mime.contains('wordprocessingml') ||
        mime == 'application/msword';
  }

  static bool _isExcelDoc(String? mimeType, String? fileName) {
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();
    return name.endsWith('.xlsx') ||
        name.endsWith('.xlsm') ||
        name.endsWith('.xls') ||
        name.endsWith('.csv') ||
        name.endsWith('.tsv') ||
        mime.contains('spreadsheetml') ||
        mime == 'application/vnd.ms-excel' ||
        mime == 'text/csv' ||
        mime == 'text/tab-separated-values';
  }

  static bool _isPowerPointDoc(String? mimeType, String? fileName) {
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();
    return name.endsWith('.pptx') ||
        name.endsWith('.ppt') ||
        mime.contains('presentationml') ||
        mime == 'application/vnd.ms-powerpoint';
  }

  static bool _isMarkdownDoc(String? mimeType, String? fileName) {
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();
    return name.endsWith('.md') ||
        name.endsWith('.markdown') ||
        name.endsWith('.mdown') ||
        name.endsWith('.mkd') ||
        mime == 'text/markdown' ||
        mime == 'text/x-markdown';
  }

  static IconData iconForMime(
    String? mimeType, {
    required bool isFolder,
    String? fileName,
  }) {
    if (isFolder) return Icons.folder_rounded;
    if (_isWordDoc(mimeType, fileName)) return Icons.article_rounded;
    if (_isExcelDoc(mimeType, fileName)) return Icons.table_chart_rounded;
    if (_isPowerPointDoc(mimeType, fileName)) return Icons.slideshow_rounded;
    if (_isMarkdownDoc(mimeType, fileName)) return Icons.description_rounded;
    if (mimeType == null) return Icons.insert_drive_file_rounded;
    if (mimeType.startsWith('image/')) return Icons.image_rounded;
    if (mimeType.startsWith('video/')) return Icons.movie_rounded;
    if (mimeType.startsWith('audio/')) return Icons.audio_file_rounded;
    if (mimeType == 'application/pdf') return Icons.picture_as_pdf_rounded;
    if (mimeType.contains('zip') ||
        mimeType.contains('tar') ||
        mimeType.contains('gzip') ||
        mimeType.contains('7z') ||
        mimeType.contains('rar')) {
      return Icons.folder_zip_rounded;
    }
    if (mimeType.startsWith('text/') ||
        mimeType.contains('json') ||
        mimeType.contains('xml') ||
        mimeType.contains('javascript')) {
      return Icons.description_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }

  static Color colorForMime(
    String? mimeType, {
    required bool isFolder,
    String? fileName,
    Color? folderColor,
  }) {
    if (isFolder) return folderColor ?? const Color(0xFFE07A3F);
    if (_isWordDoc(mimeType, fileName)) return const Color(0xFF2B7CD3);
    if (_isExcelDoc(mimeType, fileName)) return const Color(0xFF1D6F42);
    if (_isPowerPointDoc(mimeType, fileName)) return const Color(0xFFD24726);
    if (_isMarkdownDoc(mimeType, fileName)) return const Color(0xFF0EA5E9);
    if (mimeType == null) return const Color(0xFF8B949E);
    if (mimeType.startsWith('image/')) return const Color(0xFF3FB950);
    if (mimeType.startsWith('video/')) return const Color(0xFFA371F7);
    if (mimeType.startsWith('audio/')) return const Color(0xFF58A6FF);
    if (mimeType == 'application/pdf') return const Color(0xFFF85149);
    if (mimeType.contains('zip') ||
        mimeType.contains('tar') ||
        mimeType.contains('gzip')) {
      return const Color(0xFFD29922);
    }
    if (mimeType.startsWith('text/')) return const Color(0xFF2AA198);
    return const Color(0xFF8B949E);
  }
}
