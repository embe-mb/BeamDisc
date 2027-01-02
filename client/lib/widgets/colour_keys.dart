import 'package:flutter/material.dart';

/// The red, green, yellow and blue buttons of a disc player's remote.
class ColourKeys extends StatelessWidget {
  const ColourKeys({super.key, required this.onPressed, this.size = 16, this.letters = false});
  final ValueChanged<String> onPressed;

  /// An HD DVD calls them A to D, and may ask for them by that name.
  final bool letters;
  static String letterOf(String name) => 'ABCD'[all.indexWhere((c) => c.$1 == name)];

  /// The coloured dot's; what can be pressed around it is larger.
  final double size;

  static const all = [
    ('red', 'Red', Color(0xFFE5484D)),
    ('green', 'Green', Color(0xFF3FB950)),
    ('yellow', 'Yellow', Color(0xFFF2C744)),
    ('blue', 'Blue', Color(0xFF4C8DFF)),
  ];

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (name, label, color) in all)
          IconButton(
            tooltip: letters ? '${letterOf(name)} button' : '$label button${size < 14 ? ' (${label[0]})' : ''}',
            padding: EdgeInsets.all(size < 14 ? 5 : 10),
            constraints: const BoxConstraints(),
            style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            onPressed: () => onPressed(name),
            icon: Container(
              width: letters ? size * 1.4 : size,
              height: letters ? size * 1.4 : size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: letters ? Colors.white12 : color,
                borderRadius: BorderRadius.circular(size / 4),
                border: Border.all(color: Colors.white54, width: 0.8),
              ),
              child: letters
                  ? Text(letterOf(name),
                      style: TextStyle(color: Colors.white, fontSize: size * 0.95, height: 1, fontWeight: FontWeight.w700),
                      textScaler: TextScaler.noScaling)
                  : null,
            ),
          ),
      ]);
}
