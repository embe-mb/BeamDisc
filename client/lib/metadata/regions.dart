/// The editions a disc can come from, for looking its film up in that
/// country's language: titles, descriptions, posters, release date and age
/// rating. Chosen by the user per disc; everything else uses North America.
library;

class DiscRegion {
  const DiscRegion(this.code, this.label);

  /// Language and country, as TMDB takes it: "ja-JP".
  final String code;
  final String label;

  String get language => code.substring(0, 2);
  String get country => code.substring(3);
}

const northAmerica = DiscRegion('en-US', 'North America (English)');

const discRegions = <DiscRegion>[
  northAmerica,
  DiscRegion('fr-CA', 'Canada (French)'),
  DiscRegion('es-MX', 'Mexico and Latin America (Spanish)'),
  DiscRegion('pt-BR', 'Brazil (Portuguese)'),
  DiscRegion('es-AR', 'Argentina (Spanish)'),
  DiscRegion('en-GB', 'United Kingdom (English)'),
  DiscRegion('en-IE', 'Ireland (English)'),
  DiscRegion('fr-FR', 'France (French)'),
  DiscRegion('de-DE', 'Germany (German)'),
  DiscRegion('de-AT', 'Austria (German)'),
  DiscRegion('de-CH', 'Switzerland (German)'),
  DiscRegion('nl-NL', 'Netherlands (Dutch)'),
  DiscRegion('nl-BE', 'Belgium (Dutch)'),
  DiscRegion('fr-BE', 'Belgium (French)'),
  DiscRegion('it-IT', 'Italy (Italian)'),
  DiscRegion('es-ES', 'Spain (Spanish)'),
  DiscRegion('pt-PT', 'Portugal (Portuguese)'),
  DiscRegion('sv-SE', 'Sweden (Swedish)'),
  DiscRegion('no-NO', 'Norway (Norwegian)'),
  DiscRegion('da-DK', 'Denmark (Danish)'),
  DiscRegion('fi-FI', 'Finland (Finnish)'),
  DiscRegion('pl-PL', 'Poland (Polish)'),
  DiscRegion('cs-CZ', 'Czech Republic (Czech)'),
  DiscRegion('hu-HU', 'Hungary (Hungarian)'),
  DiscRegion('el-GR', 'Greece (Greek)'),
  DiscRegion('tr-TR', 'Turkey (Turkish)'),
  DiscRegion('ru-RU', 'Russia (Russian)'),
  DiscRegion('uk-UA', 'Ukraine (Ukrainian)'),
  DiscRegion('ja-JP', 'Japan (Japanese)'),
  DiscRegion('ko-KR', 'South Korea (Korean)'),
  DiscRegion('zh-CN', 'China (Simplified Chinese)'),
  DiscRegion('zh-TW', 'Taiwan (Traditional Chinese)'),
  DiscRegion('zh-HK', 'Hong Kong (Traditional Chinese)'),
  DiscRegion('th-TH', 'Thailand (Thai)'),
  DiscRegion('hi-IN', 'India (Hindi)'),
  DiscRegion('en-IN', 'India (English)'),
  DiscRegion('en-AU', 'Australia (English)'),
  DiscRegion('en-NZ', 'New Zealand (English)'),
];

/// The region for a stored code; North America if none or unknown.
DiscRegion regionFor(String? code) => discRegions.firstWhere((r) => r.code == code, orElse: () => northAmerica);
