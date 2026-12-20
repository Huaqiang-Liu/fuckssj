import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/core/amount_expression.dart';

void main() {
  group('运算符识别', () {
    test('纯数字不触发结果框', () {
      expect(amountExpressionHasOperator('12.5'), isFalse);
      expect(amountExpressionHasOperator(''), isFalse);
      expect(amountExpressionHasOperator('  '), isFalse);
      expect(amountExpressionHasOperator('.5'), isFalse);
    });

    test('出现运算符即触发结果框', () {
      expect(amountExpressionHasOperator('1+2'), isTrue);
      expect(amountExpressionHasOperator('1-2'), isTrue);
      expect(amountExpressionHasOperator('2×3'), isTrue);
      expect(amountExpressionHasOperator('6÷2'), isTrue);
      expect(amountExpressionHasOperator('(1)'), isTrue);
      expect(amountExpressionHasOperator('（1）'), isTrue);
      expect(amountExpressionHasOperator('-5'), isTrue);
    });
  });

  group('求值', () {
    test('空输入', () {
      expect(
        evaluateAmountExpression('').status,
        AmountExpressionStatus.empty,
      );
    });

    test('纯数字返回 plain', () {
      final result = evaluateAmountExpression('12.50');
      expect(result.status, AmountExpressionStatus.plain);
      expect(result.value, 12.5);
    });

    test('四则运算与优先级', () {
      expect(evaluateAmountExpression('2+3*4').value, 14);
      expect(evaluateAmountExpression('2*3+4').value, 10);
      expect(evaluateAmountExpression('10-4-3').value, 3);
      expect(evaluateAmountExpression('8/4/2').value, 1);
      expect(evaluateAmountExpression('1.5+2.25').value, 3.75);
    });

    test('括号与嵌套', () {
      expect(evaluateAmountExpression('(2+3)*4').value, 20);
      expect(evaluateAmountExpression('((1+2)*(3+4))').value, 21);
      expect(evaluateAmountExpression('100-(20+30)').value, 50);
    });

    test('全角运算符与空格', () {
      expect(evaluateAmountExpression('（2＋3）×4').value, 20);
      expect(evaluateAmountExpression('6 ÷ 2').value, 3);
      expect(evaluateAmountExpression('10－4').value, 6);
      expect(evaluateAmountExpression('1．5＋1').value, 2.5);
    });

    test('一元正负号', () {
      expect(evaluateAmountExpression('-5+8').value, 3);
      expect(evaluateAmountExpression('3*-2').value, -6);
      expect(evaluateAmountExpression('-(2+3)').value, -5);
    });

    test('除零给出明确错误', () {
      final result = evaluateAmountExpression('5/0');
      expect(result.status, AmountExpressionStatus.error);
      expect(result.error, '除数不能为 0');
      expect(evaluateAmountExpression('5/(3-3)').error, '除数不能为 0');
      expect(evaluateAmountExpression('1÷0').error, '除数不能为 0');
    });

    test('不完整表达式', () {
      expect(
        evaluateAmountExpression('12+').error,
        '表达式不完整',
      );
      expect(evaluateAmountExpression('*3').error, '包含无法识别的字符');
      expect(evaluateAmountExpression('1++').error, '表达式不完整');
    });

    test('括号不匹配', () {
      expect(evaluateAmountExpression('(1+2').error, '括号不匹配');
      expect(evaluateAmountExpression('1+2)').error, '括号不匹配');
      expect(evaluateAmountExpression('()').error, '括号不匹配');
    });

    test('无法识别的字符', () {
      expect(evaluateAmountExpression('1+a').error, '包含无法识别的字符');
      expect(evaluateAmountExpression('1..2+3').error, '表达式不完整');
    });

    test('结果超出范围', () {
      expect(
        evaluateAmountExpression('999999999999*1000').error,
        '金额超出范围',
      );
    });

    test('展示文本保留两位小数', () {
      expect(evaluateAmountExpression('2+3*4').displayText, '= 14.00');
      expect(evaluateAmountExpression('10/3').displayText, '= 3.33');
      expect(evaluateAmountExpression('5-8').displayText, '= -3.00');
      expect(formatAmountValue(0), '0.00');
      expect(formatAmountValue(-0.0), '0.00');
    });

    test('超长输入被拒绝', () {
      final long = '1+' * 150 + '1';
      expect(evaluateAmountExpression(long).error, '表达式过长');
    });
  });
}
