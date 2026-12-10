import 'package:flutter/widgets.dart';

/// The BeamDisc logo, [size] logical pixels across.
class BeamDiscLogo extends StatelessWidget {
  const BeamDiscLogo({super.key, this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/brand/logo_512.png',
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'BeamDisc',
      );
}
