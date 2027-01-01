import 'package:flutter/material.dart';

import '../app_state/project_info.dart';
import '../theme/app_colors.dart';
import '../widgets/ambient_glow.dart';
import '../widgets/duo_layout.dart';
import '../widgets/page_header.dart';
import '../widgets/page_layout.dart';

/// 「关于我们」正文只展示应用图标和名称。
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    return Scaffold(
      backgroundColor: colors.page,
      body: AmbientGlow(
        child: AdaptivePage(child: Builder(builder: _buildContent)),
      ),
    );
  }

  /// 按 Duo 竖栏之外的可用宽度居中显示图标和名称。
  Widget _buildContent(BuildContext context) {
    final AppColors colors = context.colors;
    final double horizontal = horizontalFormPadding(context);
    return Column(
      children: <Widget>[
        const PageHeader(title: '关于我们'),
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Image.asset(
                      'assets/images/logo-transparent-sizes/logo-transparent-512.png',
                      width: 104,
                      height: 104,
                      fit: BoxFit.contain,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      appDisplayName,
                      style: TextStyle(
                        fontSize: 21,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
