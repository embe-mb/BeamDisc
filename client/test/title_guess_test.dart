import 'package:beamdisc/metadata/title_guess.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('typical disc names', () {
    const cases = {
      'NINE_LIVES.ISO': TitleGuess('NINE LIVES', null),
      'X2.ISO': TitleGuess('X2', null),
      'Ants Afloat (1998)': TitleGuess('Ants Afloat', 1998),
      'R.U.R. (2008)': TitleGuess('R.U.R.', 2008),
      'A Garden Story (Japanese DVD) [2025].iso': TitleGuess('A Garden Story', 2025),
      'Crossings.1986.DVDRip.VOB_IFO': TitleGuess('Crossings', 1986),
      'The.Long.Summer.1965.REMASTERED.COMPLETE.BLURAY-GROUP': TitleGuess('The Long Summer', 1965),
      'Hammerfall 1983 NTSC DVD9 DD 2.0': TitleGuess('Hammerfall', 1983),
      'Hard.Ca\$h.1990.DVD.DVD5.VOB IFO': TitleGuess('Hard Ca\$h', 1990),
      'THE_BUILDERS 2006.ISO': TitleGuess('THE BUILDERS', 2006),
      'Smit & De Vries (1979) [PAL]': TitleGuess('Smit & De Vries', 1979),
      'Spam.com (2000) DVD': TitleGuess('Spam.com', 2000),
      'Rocket the Rabbit 2 [2022].iso': TitleGuess('Rocket the Rabbit 2', 2022),
      'Smog - Attack of the Swamp Mutants (1986)': TitleGuess('Smog - Attack of the Swamp Mutants', 1986),
      'DJ Echo & The Loop - ReWiNd (2001)': TitleGuess('DJ Echo & The Loop - ReWiNd', 2001),
      'BOX_2_HYPERBOX.ISO': TitleGuess('BOX 2 HYPERBOX', null),
      'Volcano Island': TitleGuess('Volcano Island', null),
    };
    cases.forEach((path, want) => expect(guessTitle(path), want, reason: path));
  });

  test('a folder that names the film wins over the file in it', () {
    expect(guessTitle('Robot College (2013)/ROBOT_COLLEGE.iso'), const TitleGuess('Robot College', 2013));
    expect(guessTitle('North Town - Louder, Faster & Uncut (JAPANESE DVD)/NORTH_TOWN'),
        const TitleGuess('North Town - Louder, Faster & Uncut', null));
    // An unrelated folder doesn't.
    expect(guessTitle('guest-share/SCREENER_DISC.iso'), const TitleGuess('SCREENER DISC', null));
  });

  test('comparing titles', () {
    expect(normalizeTitle('The Lighthouse Keeper'), 'lighthouse keeper');
    expect(titleSimilarity('Mr Smith', 'Mr. Smith'), 1);
    expect(titleSimilarity('Salt & Pepper', 'Salt and Pepper'), 1);
    expect(titleSimilarity('Harbor II', 'Harbor'), lessThan(1));
    expect(titleSimilarity("Marys Garden", "Mary's Garden"), 1);
    expect(titleSimilarity('Ranger IV', 'Ranger 4'), 1);
    expect(titleSimilarity('Night Before Spring', 'The Night Before Spring'), 1);
    expect(titleSimilarity('Cold Snap 5', 'Cold Snap V'), 1);
    expect(titleSimilarity('Cold Snap 5', 'Cold Snap IV'), lessThan(0.7));
  });
}
