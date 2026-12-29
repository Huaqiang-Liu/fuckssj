/// 金额输入框的表达式识别与求值。
///
/// 左侧输入框允许输入纯数字或包含 + - * / ( ) 的算式；
/// 只有出现运算符时才在右侧展示计算结果。
library;

/// 表达式求值结果的状态。
enum AmountExpressionStatus {
  /// 输入为空。
  empty,

  /// 输入是单独的数字，不需要展示结果框。
  plain,

  /// 输入是算式且求值成功。
  value,

  /// 输入是算式但无法求值（不完整、除零等）。
  error,
}

class AmountExpressionResult {
  const AmountExpressionResult({required this.status, this.value, this.error});

  final AmountExpressionStatus status;
  final double? value;
  final String? error;

  bool get hasValue => status == AmountExpressionStatus.value && value != null;

  /// 结果框展示文本，例如 “14.00” 或错误提示。
  /// 结果框本身已表明是左侧表达式的结果，不再带 “=” 前缀。
  String get displayText {
    if (hasValue) {
      return formatAmountValue(value!);
    }
    return error ?? '';
  }
}

/// 允许在金额输入框中出现的字符（含全角运算符与空格）。
final RegExp amountExpressionAllowedChars = RegExp(
  r'[0-9+\-*/(). ×÷（）＋－．]',
);

const Map<String, String> _normalizationMap = {
  '＋': '+',
  '－': '-',
  '−': '-',
  '×': '*',
  '✕': '*',
  '÷': '/',
  '（': '(',
  '）': ')',
  '．': '.',
};

/// 把全角运算符等归一化为 ASCII，并去掉空白。
String normalizeAmountExpression(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    final char = String.fromCharCode(rune);
    if (char.trim().isEmpty) {
      continue;
    }
    buffer.write(_normalizationMap[char] ?? char);
  }
  return buffer.toString();
}

/// 输入中是否出现运算符（出现即需要展示右侧结果框）。
bool amountExpressionHasOperator(String input) {
  return normalizeAmountExpression(input).contains(RegExp(r'[+\-*/()]'));
}

/// 金额展示/保存统一保留两位小数。
String formatAmountValue(double value) {
  if (value == 0) {
    return '0.00';
  }
  return value.toStringAsFixed(2);
}

const double _maxAmount = 999999999999;

/// 求值入口。纯数字返回 [AmountExpressionStatus.plain]，
/// 算式返回 value 或 error。
AmountExpressionResult evaluateAmountExpression(String input) {
  final text = normalizeAmountExpression(input);
  if (text.isEmpty) {
    return const AmountExpressionResult(status: AmountExpressionStatus.empty);
  }
  if (text.length > 200) {
    return const AmountExpressionResult(
      status: AmountExpressionStatus.error,
      error: '表达式过长',
    );
  }
  if (!amountExpressionHasOperator(text)) {
    final plain = double.tryParse(text);
    if (plain == null || !plain.isFinite) {
      return const AmountExpressionResult(
        status: AmountExpressionStatus.error,
        error: '数字格式不正确',
      );
    }
    return AmountExpressionResult(
      status: AmountExpressionStatus.plain,
      value: plain,
    );
  }
  try {
    final value = _Parser(text).parse();
    if (!value.isFinite || value.abs() > _maxAmount) {
      return const AmountExpressionResult(
        status: AmountExpressionStatus.error,
        error: '金额超出范围',
      );
    }
    return AmountExpressionResult(
      status: AmountExpressionStatus.value,
      value: value,
    );
  } on _ExpressionError catch (error) {
    return AmountExpressionResult(
      status: AmountExpressionStatus.error,
      error: error.message,
    );
  }
}

class _ExpressionError implements Exception {
  const _ExpressionError(this.message);
  final String message;
}

/// 递归下降解析：expr := term (('+'|'-') term)*
/// term := factor (('*'|'/') factor)*
/// factor := ('+'|'-') factor | '(' expr ')' | number
class _Parser {
  _Parser(this.text);

  final String text;
  int _pos = 0;

  static final RegExp _numberPattern = RegExp(r'\d+(\.\d*)?|\.\d+');

  double parse() {
    final value = _expression();
    if (_pos != text.length) {
      if (text[_pos] == ')') {
        throw const _ExpressionError('括号不匹配');
      }
      throw const _ExpressionError('表达式不完整');
    }
    return value;
  }

  double _expression() {
    var value = _term();
    while (_pos < text.length) {
      final char = text[_pos];
      if (char == '+') {
        _pos++;
        value += _term();
      } else if (char == '-') {
        _pos++;
        value -= _term();
      } else {
        break;
      }
    }
    return value;
  }

  double _term() {
    var value = _factor();
    while (_pos < text.length) {
      final char = text[_pos];
      if (char == '*') {
        _pos++;
        value *= _factor();
      } else if (char == '/') {
        _pos++;
        final divisor = _factor();
        if (divisor == 0) {
          throw const _ExpressionError('除数不能为 0');
        }
        value /= divisor;
      } else {
        break;
      }
    }
    return value;
  }

  double _factor() {
    if (_pos >= text.length) {
      throw const _ExpressionError('表达式不完整');
    }
    final char = text[_pos];
    if (char == '+') {
      _pos++;
      return _factor();
    }
    if (char == '-') {
      _pos++;
      return -_factor();
    }
    if (char == '(') {
      _pos++;
      final value = _expression();
      if (_pos >= text.length || text[_pos] != ')') {
        throw const _ExpressionError('括号不匹配');
      }
      _pos++;
      return value;
    }
    final match = _numberPattern.matchAsPrefix(text, _pos);
    if (match == null) {
      if (char == ')') {
        throw const _ExpressionError('括号不匹配');
      }
      throw const _ExpressionError('包含无法识别的字符');
    }
    _pos = match.end;
    final value = double.tryParse(match.group(0)!);
    if (value == null) {
      throw const _ExpressionError('数字格式不正确');
    }
    return value;
  }
}
