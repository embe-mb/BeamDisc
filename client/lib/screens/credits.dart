import 'package:flutter/material.dart';

import '../system_insets.dart';

/// An idea that someone gave BeamDisc.
class Credit {
  const Credit(this.icon, this.idea, this.name, this.what, this.since);
  final IconData icon;
  final String idea;

  /// Their name on Reddit.
  final String name;
  final String what;

  /// The version that first had it.
  final String since;
}

const credits = [
  Credit(Icons.sort_by_alpha, 'Titles sorted without "The"', 'TurbinesAreAMust',
      'Films and shows are in order of the word after The, A or An.', '0.1.9'),
  Credit(Icons.image_outlined, 'Your own posters', 'TurbinesAreAMust',
      "Pictures in a film's or show's folder are used for its poster.", '0.1.9'),
  Credit(Icons.view_in_ar_outlined, '3D Blu-rays', 'Mr_Anderssarian',
      'Played in 3D, for a 3D TV, projector or headset.', '0.1.9'),
  Credit(Icons.picture_in_picture_alt_outlined, 'Picture-in-picture', 'Mr_Anderssarian',
      'The small second video that some discs have over the film.', '0.1.9'),
  Credit(Icons.subtitles_outlined, 'Text subtitles on Blu-rays', 'Mr_Anderssarian',
      "Subtitles that are kept as text on the disc, in the disc's own style.", '0.1.9'),
  Credit(Icons.auto_awesome_outlined, 'Film look', 'PurvisTV',
      'A little sharpening and film grain for DVDs and Video CDs.', '0.1.9'),
];

/// Settings › Credits: the people whose ideas are in BeamDisc.
class CreditsScreen extends StatelessWidget {
  const CreditsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Credits')),
      // (Not a ListView: the arrows only find cards that are there.)
      body: SingleChildScrollView(
        padding: clearOfSystemBars(context, const EdgeInsets.fromLTRB(16, 8, 16, 32)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
            child: Text('BeamDisc is better for the ideas of the people who use it. Thank you.',
                style: t.textTheme.bodyLarge),
          ),
          for (final (i, c) in credits.indexed)
            // Nothing to press, but a remote has to get to each to scroll.
            Focus(
              autofocus: i == 0,
              child: Card(
                child: ListTile(
                  leading: Icon(c.icon, color: t.colorScheme.primary),
                  title: Text(c.idea),
                  subtitle: Text.rich(TextSpan(children: [
                    TextSpan(
                        text: 'u/${c.name}',
                        style: TextStyle(fontWeight: FontWeight.w700, color: t.colorScheme.onSurface)),
                    TextSpan(text: ' on Reddit · since ${c.since}\n${c.what}'),
                  ])),
                  isThreeLine: true,
                ),
              ),
            ),
        ]),
      ),
    );
  }
}
