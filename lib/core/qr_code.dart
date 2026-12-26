import 'dart:convert';

/// 零第三方依赖的 QR Code 编码器（Model 2 · 字节模式 · 纠错级别 M · 版本 1–15）。
///
/// 只实现本项目扫码登录所需的最小集合：文本按 UTF-8 写入字节模式，自动挑选能装下的
/// 最小版本，按 ISO/IEC 18004 生成纠错码、交织、功能图形、8 种掩码择优并写入格式/版本信息。
/// 算法结构参考公开的 Nayuki QR Code generator（MIT），用 Dart 重写并裁剪掉数字/字母模式。
class QrCode {
  QrCode._(this.version, this.size, this.modules, this.mask);

  /// 版本 1–15
  final int version;

  /// 边长（模块数）= 17 + 4 * version
  final int size;

  /// modules[y][x]：true = 深色模块
  final List<List<bool>> modules;

  /// 最终选用的掩码 0–7
  final int mask;

  bool isDark(int x, int y) => modules[y][x];

  /// 版本 1–15 在纠错级别 M 下的每块纠错码字数与分块数
  static const List<int> _eccPerBlock = <int>[
    0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, //
  ];
  static const List<int> _numBlocks = <int>[
    0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, //
  ];

  /// 版本 1–15 的对齐图形中心坐标
  static const List<List<int>> _alignPos = <List<int>>[
    <int>[],
    <int>[],
    <int>[6, 18],
    <int>[6, 22],
    <int>[6, 26],
    <int>[6, 30],
    <int>[6, 34],
    <int>[6, 22, 38],
    <int>[6, 24, 42],
    <int>[6, 26, 46],
    <int>[6, 28, 50],
    <int>[6, 30, 54],
    <int>[6, 32, 58],
    <int>[6, 34, 62],
    <int>[6, 26, 46, 66],
    <int>[6, 26, 48, 70],
  ];

  static const int _maxVersion = 15;
  static const int _penalty1 = 3;
  static const int _penalty2 = 3;
  static const int _penalty3 = 40;
  static const int _penalty4 = 10;

  /// 把文本编码成二维码矩阵。
  static QrCode encodeText(String text) => _encodeBytes(utf8.encode(text));

  /// 原始码字总数（数据 + 纠错）在版本 v 下的值。
  static int _rawCodewords(int v) => _numRawDataModules(v) ~/ 8;

  static int _numRawDataModules(int v) {
    int result = (16 * v + 128) * v + 64;
    if (v >= 2) {
      final numAlign = v ~/ 7 + 2;
      result -= (25 * numAlign - 10) * numAlign - 55;
      if (v >= 7) result -= 36;
    }
    return result;
  }

  static int _dataCodewords(int v) => _rawCodewords(v) - _eccPerBlock[v] * _numBlocks[v];

  /// 该版本在字节模式下能装的最大字节数。
  static int _byteCapacity(int v) {
    final countBits = v <= 9 ? 8 : 16;
    final bits = _dataCodewords(v) * 8 - 4 - countBits;
    return bits ~/ 8;
  }

  static QrCode _encodeBytes(List<int> data) {
    int version = 0;
    for (int v = 1; v <= _maxVersion; v++) {
      if (data.length <= _byteCapacity(v)) {
        version = v;
        break;
      }
    }
    if (version == 0) {
      throw ArgumentError('内容过长 · ${data.length} 字节 · 超出 QR 版本 $_maxVersion 容量');
    }

    // 1) 位流：模式指示符 0100 + 字符计数 + 字节 + 终止符 + 补位
    final bits = <int>[];
    void append(int val, int len) {
      for (int i = len - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    append(0x4, 4); // 字节模式
    append(data.length, version <= 9 ? 8 : 16);
    for (final b in data) {
      append(b, 8);
    }
    final capacityBits = _dataCodewords(version) * 8;
    final term = capacityBits - bits.length;
    append(0, term < 4 ? term : 4);
    append(0, (8 - bits.length % 8) % 8);
    for (int pad = 0xEC; bits.length < capacityBits; pad ^= 0xEC ^ 0x11) {
      append(pad, 8);
    }

    final dataCodewords = List<int>.generate(_dataCodewords(version), (i) {
      int b = 0;
      for (int j = 0; j < 8; j++) {
        b = (b << 1) | bits[i * 8 + j];
      }
      return b;
    });

    // 2) 纠错码与分块交织
    final allCodewords = _addEccAndInterleave(dataCodewords, version);

    // 3) 矩阵
    final size = version * 4 + 17;
    final modules = List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));
    final isFunction = List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));

    void setFunction(int x, int y, bool dark) {
      modules[y][x] = dark;
      isFunction[y][x] = true;
    }

    void drawFinder(int cx, int cy) {
      for (int dy = -4; dy <= 4; dy++) {
        for (int dx = -4; dx <= 4; dx++) {
          final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          final xx = cx + dx;
          final yy = cy + dy;
          if (xx >= 0 && xx < size && yy >= 0 && yy < size) {
            setFunction(xx, yy, dist != 2 && dist != 4);
          }
        }
      }
    }

    void drawAlignment(int cx, int cy) {
      for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
          final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          setFunction(cx + dx, cy + dy, dist != 1);
        }
      }
    }

    void drawFormatBits(int mask) {
      // 纠错级别 M 的两位指示符为 00
      final data = mask;
      int rem = data;
      for (int i = 0; i < 10; i++) {
        rem = (rem << 1) ^ ((rem >> 9) * 0x537);
      }
      final fmt = ((data << 10) | rem) ^ 0x5412;
      bool bit(int i) => ((fmt >> i) & 1) != 0;
      for (int i = 0; i <= 5; i++) {
        setFunction(8, i, bit(i));
      }
      setFunction(8, 7, bit(6));
      setFunction(8, 8, bit(7));
      setFunction(7, 8, bit(8));
      for (int i = 9; i < 15; i++) {
        setFunction(14 - i, 8, bit(i));
      }
      for (int i = 0; i < 8; i++) {
        setFunction(size - 1 - i, 8, bit(i));
      }
      for (int i = 8; i < 15; i++) {
        setFunction(8, size - 15 + i, bit(i));
      }
      setFunction(8, size - 8, true); // 固定的深色模块
    }

    void drawVersionBits() {
      if (version < 7) return;
      int rem = version;
      for (int i = 0; i < 12; i++) {
        rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
      }
      final bitsV = (version << 12) | rem;
      for (int i = 0; i < 18; i++) {
        final dark = ((bitsV >> i) & 1) != 0;
        final a = size - 11 + i % 3;
        final b = i ~/ 3;
        setFunction(a, b, dark);
        setFunction(b, a, dark);
      }
    }

    // 功能图形：定位图形 + 分隔符、时序图形、对齐图形、格式/版本信息
    for (int i = 0; i < size; i++) {
      setFunction(6, i, i % 2 == 0);
      setFunction(i, 6, i % 2 == 0);
    }
    drawFinder(3, 3);
    drawFinder(size - 4, 3);
    drawFinder(3, size - 4);
    final pos = _alignPos[version];
    for (int i = 0; i < pos.length; i++) {
      for (int j = 0; j < pos.length; j++) {
        // 跳过与三个定位图形重叠的角落
        if ((i == 0 && j == 0) || (i == 0 && j == pos.length - 1) || (i == pos.length - 1 && j == 0)) {
          continue;
        }
        drawAlignment(pos[i], pos[j]);
      }
    }
    drawFormatBits(0);
    drawVersionBits();

    // 4) 之字形写入数据位（跳过功能模块）
    int bitIndex = 0;
    final totalBits = allCodewords.length * 8;
    for (int right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5; // 跳过竖直时序列
      for (int vert = 0; vert < size; vert++) {
        for (int j = 0; j < 2; j++) {
          final x = right - j;
          final upward = ((right + 1) & 2) == 0;
          final y = upward ? size - 1 - vert : vert;
          if (!isFunction[y][x] && bitIndex < totalBits) {
            modules[y][x] = ((allCodewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
            bitIndex++;
          }
        }
      }
    }

    // 5) 8 种掩码择优
    void applyMask(int m) {
      for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
          if (isFunction[y][x]) continue;
          bool invert;
          switch (m) {
            case 0:
              invert = (x + y) % 2 == 0;
              break;
            case 1:
              invert = y % 2 == 0;
              break;
            case 2:
              invert = x % 3 == 0;
              break;
            case 3:
              invert = (x + y) % 3 == 0;
              break;
            case 4:
              invert = (x ~/ 3 + y ~/ 2) % 2 == 0;
              break;
            case 5:
              invert = x * y % 2 + x * y % 3 == 0;
              break;
            case 6:
              invert = (x * y % 2 + x * y % 3) % 2 == 0;
              break;
            default:
              invert = ((x + y) % 2 + x * y % 3) % 2 == 0;
          }
          if (invert) modules[y][x] = !modules[y][x];
        }
      }
    }

    int penaltyScore() {
      int result = 0;
      // 行、列：连续同色 + 类定位图形
      for (int pass = 0; pass < 2; pass++) {
        for (int a = 0; a < size; a++) {
          bool runColor = false;
          int runLen = 0;
          final history = List<int>.filled(7, 0);
          for (int b = 0; b < size; b++) {
            final dark = pass == 0 ? modules[a][b] : modules[b][a];
            if (dark == runColor) {
              runLen++;
              if (runLen == 5) {
                result += _penalty1;
              } else if (runLen > 5) {
                result++;
              }
            } else {
              _addRunHistory(history, runLen, size);
              if (!runColor) {
                result += _countFinderPatterns(history) * _penalty3;
              }
              runColor = dark;
              runLen = 1;
            }
          }
          // 收尾：若最后一段是深色先结算，再补一圈浅色边界
          if (runColor) {
            _addRunHistory(history, runLen, size);
            runLen = 0;
          }
          runLen += size;
          _addRunHistory(history, runLen, size);
          result += _countFinderPatterns(history) * _penalty3;
        }
      }
      // 2×2 同色块
      for (int y = 0; y < size - 1; y++) {
        for (int x = 0; x < size - 1; x++) {
          final c = modules[y][x];
          if (c == modules[y][x + 1] && c == modules[y + 1][x] && c == modules[y + 1][x + 1]) {
            result += _penalty2;
          }
        }
      }
      // 深浅比例
      int darkCount = 0;
      for (final row in modules) {
        for (final d in row) {
          if (d) darkCount++;
        }
      }
      final total = size * size;
      final k = ((darkCount * 20 - total * 10).abs() + total - 1) ~/ total - 1;
      result += k * _penalty4;
      return result;
    }

    int bestMask = 0;
    int bestPenalty = 1 << 60;
    for (int m = 0; m < 8; m++) {
      applyMask(m);
      drawFormatBits(m);
      final p = penaltyScore();
      if (p < bestPenalty) {
        bestPenalty = p;
        bestMask = m;
      }
      applyMask(m);
    }
    applyMask(bestMask);
    drawFormatBits(bestMask);

    return QrCode._(version, size, modules, bestMask);
  }

  static void _addRunHistory(List<int> history, int runLen, int size) {
    int len = runLen;
    if (history[0] == 0) len += size; // 首段补浅色边界
    for (int i = history.length - 1; i >= 1; i--) {
      history[i] = history[i - 1];
    }
    history[0] = len;
  }

  static int _countFinderPatterns(List<int> h) {
    final n = h[1];
    final core = n > 0 && h[2] == n && h[3] == n * 3 && h[4] == n && h[5] == n;
    if (!core) return 0;
    return (h[0] >= n * 4 && h[6] >= n ? 1 : 0) + (h[6] >= n * 4 && h[0] >= n ? 1 : 0);
  }

  // ─────────────── Reed-Solomon（GF(256)，本原多项式 0x11D） ───────────────

  static int _gfMul(int x, int y) {
    int z = 0;
    for (int i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >> 7) * 0x11D);
      z ^= ((y >> i) & 1) * x;
    }
    return z & 0xFF;
  }

  static List<int> _rsDivisor(int degree) {
    final result = List<int>.filled(degree, 0);
    result[degree - 1] = 1;
    int root = 1;
    for (int i = 0; i < degree; i++) {
      for (int j = 0; j < degree; j++) {
        result[j] = _gfMul(result[j], root);
        if (j + 1 < degree) result[j] ^= result[j + 1];
      }
      root = _gfMul(root, 0x02);
    }
    return result;
  }

  static List<int> _rsRemainder(List<int> data, List<int> divisor) {
    final result = List<int>.filled(divisor.length, 0);
    for (final b in data) {
      final factor = b ^ result[0];
      for (int i = 0; i < divisor.length - 1; i++) {
        result[i] = result[i + 1];
      }
      result[divisor.length - 1] = 0;
      for (int i = 0; i < divisor.length; i++) {
        result[i] ^= _gfMul(divisor[i], factor);
      }
    }
    return result;
  }

  static List<int> _addEccAndInterleave(List<int> data, int version) {
    final numBlocks = _numBlocks[version];
    final blockEccLen = _eccPerBlock[version];
    final rawCodewords = _rawCodewords(version);
    final numShortBlocks = numBlocks - rawCodewords % numBlocks;
    final shortBlockLen = rawCodewords ~/ numBlocks;

    final blocks = <List<int>>[];
    final rsDiv = _rsDivisor(blockEccLen);
    int k = 0;
    for (int i = 0; i < numBlocks; i++) {
      final datLen = shortBlockLen - blockEccLen + (i < numShortBlocks ? 0 : 1);
      final dat = data.sublist(k, k + datLen);
      k += datLen;
      final ecc = _rsRemainder(dat, rsDiv);
      final block = <int>[...dat];
      if (i < numShortBlocks) block.add(0); // 短块补一个占位字节，保证所有块等长
      block.addAll(ecc);
      blocks.add(block);
    }

    final result = <int>[];
    final blockLen = blocks[0].length;
    for (int i = 0; i < blockLen; i++) {
      for (int j = 0; j < numBlocks; j++) {
        if (i != shortBlockLen - blockEccLen || j >= numShortBlocks) {
          result.add(blocks[j][i]);
        }
      }
    }
    return result;
  }
}