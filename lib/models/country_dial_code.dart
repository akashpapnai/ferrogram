import 'dart:ui';

/// Country entry used by the onboarding phone-number country code selector.
class CountryDialCode {
  const CountryDialCode({
    required this.isoCode,
    required this.name,
    required this.dialCode,
  });

  final String isoCode;
  final String name;
  final String dialCode; // Without leading '+'

  String get displayDialCode => '+$dialCode';

  /// Converts a 2-letter ISO 3166-1 alpha-2 code into its regional flag emoji.
  String get flag {
    final upper = isoCode.toUpperCase();
    if (upper.length != 2) return '';
    return String.fromCharCodes(
      upper.codeUnits.map((c) => 0x1F1E6 + (c - 0x41)),
    );
  }

  /// Picks a sensible default country using the device locale first, then
  /// timezone offset (useful on Linux desktops configured with `en_US`),
  /// falling back to United States (`+1`).
  static CountryDialCode detectDefault() {
    final localeCountry = PlatformDispatcher.instance.locale.countryCode?.toUpperCase();
    if (localeCountry != null && localeCountry.isNotEmpty) {
      // On desktop Linux `en_US` is often the default even outside the US,
      // so let a specific IST offset win when locale is unset or US.
      final offsetMinutes = DateTime.now().timeZoneOffset.inMinutes;
      if (localeCountry == 'US' && offsetMinutes == 330) {
        return byIso('IN');
      }
      final match = all.where((c) => c.isoCode == localeCountry);
      if (match.isNotEmpty) return match.first;
    }

    final offsetMinutes = DateTime.now().timeZoneOffset.inMinutes;
    if (offsetMinutes == 330) return byIso('IN');
    if (offsetMinutes == 345) return byIso('NP');
    if (offsetMinutes == 360) return byIso('BD');
    if (offsetMinutes == 300) return byIso('PK');
    if (offsetMinutes == 480) return byIso('SG');
    if (offsetMinutes == 540) return byIso('JP');
    if (offsetMinutes == 0) return byIso('GB');
    return byIso('US');
  }

  static CountryDialCode byIso(String isoCode) {
    final upper = isoCode.toUpperCase();
    return all.firstWhere(
      (c) => c.isoCode == upper,
      orElse: () => all.first,
    );
  }

  /// Matches the longest known dial code prefix from an international phone
  /// string starting with `+` (e.g. `+919876543210` -> India + `9876543210`).
  static ({CountryDialCode country, String nationalDigits})? tryParseInternational(
    String input,
  ) {
    final trimmed = input.trim();
    if (!trimmed.startsWith('+')) return null;
    final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;

    CountryDialCode? best;
    for (final c in all) {
      if (digits.startsWith(c.dialCode)) {
        if (best == null || c.dialCode.length > best.dialCode.length) {
          best = c;
        }
      }
    }
    if (best == null) return null;
    return (
      country: best,
      nationalDigits: digits.substring(best.dialCode.length),
    );
  }

  /// Comprehensive sorted list of countries and territories supported by Telegram.
  static const List<CountryDialCode> all = [
    CountryDialCode(isoCode: 'AF', name: 'Afghanistan', dialCode: '93'),
    CountryDialCode(isoCode: 'AL', name: 'Albania', dialCode: '355'),
    CountryDialCode(isoCode: 'DZ', name: 'Algeria', dialCode: '213'),
    CountryDialCode(isoCode: 'AD', name: 'Andorra', dialCode: '376'),
    CountryDialCode(isoCode: 'AO', name: 'Angola', dialCode: '244'),
    CountryDialCode(isoCode: 'AR', name: 'Argentina', dialCode: '54'),
    CountryDialCode(isoCode: 'AM', name: 'Armenia', dialCode: '374'),
    CountryDialCode(isoCode: 'AU', name: 'Australia', dialCode: '61'),
    CountryDialCode(isoCode: 'AT', name: 'Austria', dialCode: '43'),
    CountryDialCode(isoCode: 'AZ', name: 'Azerbaijan', dialCode: '994'),
    CountryDialCode(isoCode: 'BH', name: 'Bahrain', dialCode: '973'),
    CountryDialCode(isoCode: 'BD', name: 'Bangladesh', dialCode: '880'),
    CountryDialCode(isoCode: 'BY', name: 'Belarus', dialCode: '375'),
    CountryDialCode(isoCode: 'BE', name: 'Belgium', dialCode: '32'),
    CountryDialCode(isoCode: 'BZ', name: 'Belize', dialCode: '501'),
    CountryDialCode(isoCode: 'BJ', name: 'Benin', dialCode: '229'),
    CountryDialCode(isoCode: 'BT', name: 'Bhutan', dialCode: '975'),
    CountryDialCode(isoCode: 'BO', name: 'Bolivia', dialCode: '591'),
    CountryDialCode(isoCode: 'BA', name: 'Bosnia & Herzegovina', dialCode: '387'),
    CountryDialCode(isoCode: 'BW', name: 'Botswana', dialCode: '267'),
    CountryDialCode(isoCode: 'BR', name: 'Brazil', dialCode: '55'),
    CountryDialCode(isoCode: 'BN', name: 'Brunei', dialCode: '673'),
    CountryDialCode(isoCode: 'BG', name: 'Bulgaria', dialCode: '359'),
    CountryDialCode(isoCode: 'BF', name: 'Burkina Faso', dialCode: '226'),
    CountryDialCode(isoCode: 'BI', name: 'Burundi', dialCode: '257'),
    CountryDialCode(isoCode: 'KH', name: 'Cambodia', dialCode: '855'),
    CountryDialCode(isoCode: 'CM', name: 'Cameroon', dialCode: '237'),
    CountryDialCode(isoCode: 'CA', name: 'Canada', dialCode: '1'),
    CountryDialCode(isoCode: 'CV', name: 'Cape Verde', dialCode: '238'),
    CountryDialCode(isoCode: 'CF', name: 'Central African Republic', dialCode: '236'),
    CountryDialCode(isoCode: 'TD', name: 'Chad', dialCode: '235'),
    CountryDialCode(isoCode: 'CL', name: 'Chile', dialCode: '56'),
    CountryDialCode(isoCode: 'CN', name: 'China', dialCode: '86'),
    CountryDialCode(isoCode: 'CO', name: 'Colombia', dialCode: '57'),
    CountryDialCode(isoCode: 'KM', name: 'Comoros', dialCode: '269'),
    CountryDialCode(isoCode: 'CG', name: 'Congo', dialCode: '242'),
    CountryDialCode(isoCode: 'CD', name: 'Congo (DRC)', dialCode: '243'),
    CountryDialCode(isoCode: 'CR', name: 'Costa Rica', dialCode: '506'),
    CountryDialCode(isoCode: 'CI', name: "Côte d'Ivoire", dialCode: '225'),
    CountryDialCode(isoCode: 'HR', name: 'Croatia', dialCode: '385'),
    CountryDialCode(isoCode: 'CU', name: 'Cuba', dialCode: '53'),
    CountryDialCode(isoCode: 'CY', name: 'Cyprus', dialCode: '357'),
    CountryDialCode(isoCode: 'CZ', name: 'Czechia', dialCode: '420'),
    CountryDialCode(isoCode: 'DK', name: 'Denmark', dialCode: '45'),
    CountryDialCode(isoCode: 'DJ', name: 'Djibouti', dialCode: '253'),
    CountryDialCode(isoCode: 'EC', name: 'Ecuador', dialCode: '593'),
    CountryDialCode(isoCode: 'EG', name: 'Egypt', dialCode: '20'),
    CountryDialCode(isoCode: 'SV', name: 'El Salvador', dialCode: '503'),
    CountryDialCode(isoCode: 'GQ', name: 'Equatorial Guinea', dialCode: '240'),
    CountryDialCode(isoCode: 'ER', name: 'Eritrea', dialCode: '291'),
    CountryDialCode(isoCode: 'EE', name: 'Estonia', dialCode: '372'),
    CountryDialCode(isoCode: 'SZ', name: 'Eswatini', dialCode: '268'),
    CountryDialCode(isoCode: 'ET', name: 'Ethiopia', dialCode: '251'),
    CountryDialCode(isoCode: 'FJ', name: 'Fiji', dialCode: '679'),
    CountryDialCode(isoCode: 'FI', name: 'Finland', dialCode: '358'),
    CountryDialCode(isoCode: 'FR', name: 'France', dialCode: '33'),
    CountryDialCode(isoCode: 'GA', name: 'Gabon', dialCode: '241'),
    CountryDialCode(isoCode: 'GM', name: 'Gambia', dialCode: '220'),
    CountryDialCode(isoCode: 'GE', name: 'Georgia', dialCode: '995'),
    CountryDialCode(isoCode: 'DE', name: 'Germany', dialCode: '49'),
    CountryDialCode(isoCode: 'GH', name: 'Ghana', dialCode: '233'),
    CountryDialCode(isoCode: 'GR', name: 'Greece', dialCode: '30'),
    CountryDialCode(isoCode: 'GT', name: 'Guatemala', dialCode: '502'),
    CountryDialCode(isoCode: 'GN', name: 'Guinea', dialCode: '224'),
    CountryDialCode(isoCode: 'GY', name: 'Guyana', dialCode: '592'),
    CountryDialCode(isoCode: 'HT', name: 'Haiti', dialCode: '509'),
    CountryDialCode(isoCode: 'HN', name: 'Honduras', dialCode: '504'),
    CountryDialCode(isoCode: 'HK', name: 'Hong Kong', dialCode: '852'),
    CountryDialCode(isoCode: 'HU', name: 'Hungary', dialCode: '36'),
    CountryDialCode(isoCode: 'IS', name: 'Iceland', dialCode: '354'),
    CountryDialCode(isoCode: 'IN', name: 'India', dialCode: '91'),
    CountryDialCode(isoCode: 'ID', name: 'Indonesia', dialCode: '62'),
    CountryDialCode(isoCode: 'IR', name: 'Iran', dialCode: '98'),
    CountryDialCode(isoCode: 'IQ', name: 'Iraq', dialCode: '964'),
    CountryDialCode(isoCode: 'IE', name: 'Ireland', dialCode: '353'),
    CountryDialCode(isoCode: 'IL', name: 'Israel', dialCode: '972'),
    CountryDialCode(isoCode: 'IT', name: 'Italy', dialCode: '39'),
    CountryDialCode(isoCode: 'JP', name: 'Japan', dialCode: '81'),
    CountryDialCode(isoCode: 'JO', name: 'Jordan', dialCode: '962'),
    CountryDialCode(isoCode: 'KZ', name: 'Kazakhstan', dialCode: '7'),
    CountryDialCode(isoCode: 'KE', name: 'Kenya', dialCode: '254'),
    CountryDialCode(isoCode: 'KW', name: 'Kuwait', dialCode: '965'),
    CountryDialCode(isoCode: 'KG', name: 'Kyrgyzstan', dialCode: '996'),
    CountryDialCode(isoCode: 'LA', name: 'Laos', dialCode: '856'),
    CountryDialCode(isoCode: 'LV', name: 'Latvia', dialCode: '371'),
    CountryDialCode(isoCode: 'LB', name: 'Lebanon', dialCode: '961'),
    CountryDialCode(isoCode: 'LS', name: 'Lesotho', dialCode: '266'),
    CountryDialCode(isoCode: 'LR', name: 'Liberia', dialCode: '231'),
    CountryDialCode(isoCode: 'LY', name: 'Libya', dialCode: '218'),
    CountryDialCode(isoCode: 'LI', name: 'Liechtenstein', dialCode: '423'),
    CountryDialCode(isoCode: 'LT', name: 'Lithuania', dialCode: '370'),
    CountryDialCode(isoCode: 'LU', name: 'Luxembourg', dialCode: '352'),
    CountryDialCode(isoCode: 'MO', name: 'Macau', dialCode: '853'),
    CountryDialCode(isoCode: 'MG', name: 'Madagascar', dialCode: '261'),
    CountryDialCode(isoCode: 'MW', name: 'Malawi', dialCode: '265'),
    CountryDialCode(isoCode: 'MY', name: 'Malaysia', dialCode: '60'),
    CountryDialCode(isoCode: 'MV', name: 'Maldives', dialCode: '960'),
    CountryDialCode(isoCode: 'ML', name: 'Mali', dialCode: '223'),
    CountryDialCode(isoCode: 'MT', name: 'Malta', dialCode: '356'),
    CountryDialCode(isoCode: 'MR', name: 'Mauritania', dialCode: '222'),
    CountryDialCode(isoCode: 'MU', name: 'Mauritius', dialCode: '230'),
    CountryDialCode(isoCode: 'MX', name: 'Mexico', dialCode: '52'),
    CountryDialCode(isoCode: 'MD', name: 'Moldova', dialCode: '373'),
    CountryDialCode(isoCode: 'MC', name: 'Monaco', dialCode: '377'),
    CountryDialCode(isoCode: 'MN', name: 'Mongolia', dialCode: '976'),
    CountryDialCode(isoCode: 'ME', name: 'Montenegro', dialCode: '382'),
    CountryDialCode(isoCode: 'MA', name: 'Morocco', dialCode: '212'),
    CountryDialCode(isoCode: 'MZ', name: 'Mozambique', dialCode: '258'),
    CountryDialCode(isoCode: 'MM', name: 'Myanmar', dialCode: '95'),
    CountryDialCode(isoCode: 'NA', name: 'Namibia', dialCode: '264'),
    CountryDialCode(isoCode: 'NP', name: 'Nepal', dialCode: '977'),
    CountryDialCode(isoCode: 'NL', name: 'Netherlands', dialCode: '31'),
    CountryDialCode(isoCode: 'NZ', name: 'New Zealand', dialCode: '64'),
    CountryDialCode(isoCode: 'NI', name: 'Nicaragua', dialCode: '505'),
    CountryDialCode(isoCode: 'NE', name: 'Niger', dialCode: '227'),
    CountryDialCode(isoCode: 'NG', name: 'Nigeria', dialCode: '234'),
    CountryDialCode(isoCode: 'MK', name: 'North Macedonia', dialCode: '389'),
    CountryDialCode(isoCode: 'NO', name: 'Norway', dialCode: '47'),
    CountryDialCode(isoCode: 'OM', name: 'Oman', dialCode: '968'),
    CountryDialCode(isoCode: 'PK', name: 'Pakistan', dialCode: '92'),
    CountryDialCode(isoCode: 'PS', name: 'Palestine', dialCode: '970'),
    CountryDialCode(isoCode: 'PA', name: 'Panama', dialCode: '507'),
    CountryDialCode(isoCode: 'PG', name: 'Papua New Guinea', dialCode: '675'),
    CountryDialCode(isoCode: 'PY', name: 'Paraguay', dialCode: '595'),
    CountryDialCode(isoCode: 'PE', name: 'Peru', dialCode: '51'),
    CountryDialCode(isoCode: 'PH', name: 'Philippines', dialCode: '63'),
    CountryDialCode(isoCode: 'PL', name: 'Poland', dialCode: '48'),
    CountryDialCode(isoCode: 'PT', name: 'Portugal', dialCode: '351'),
    CountryDialCode(isoCode: 'QA', name: 'Qatar', dialCode: '974'),
    CountryDialCode(isoCode: 'RO', name: 'Romania', dialCode: '40'),
    CountryDialCode(isoCode: 'RU', name: 'Russia', dialCode: '7'),
    CountryDialCode(isoCode: 'RW', name: 'Rwanda', dialCode: '250'),
    CountryDialCode(isoCode: 'SA', name: 'Saudi Arabia', dialCode: '966'),
    CountryDialCode(isoCode: 'SN', name: 'Senegal', dialCode: '221'),
    CountryDialCode(isoCode: 'RS', name: 'Serbia', dialCode: '381'),
    CountryDialCode(isoCode: 'SL', name: 'Sierra Leone', dialCode: '232'),
    CountryDialCode(isoCode: 'SG', name: 'Singapore', dialCode: '65'),
    CountryDialCode(isoCode: 'SK', name: 'Slovakia', dialCode: '421'),
    CountryDialCode(isoCode: 'SI', name: 'Slovenia', dialCode: '386'),
    CountryDialCode(isoCode: 'SO', name: 'Somalia', dialCode: '252'),
    CountryDialCode(isoCode: 'ZA', name: 'South Africa', dialCode: '27'),
    CountryDialCode(isoCode: 'KR', name: 'South Korea', dialCode: '82'),
    CountryDialCode(isoCode: 'ES', name: 'Spain', dialCode: '34'),
    CountryDialCode(isoCode: 'LK', name: 'Sri Lanka', dialCode: '94'),
    CountryDialCode(isoCode: 'SD', name: 'Sudan', dialCode: '249'),
    CountryDialCode(isoCode: 'SR', name: 'Suriname', dialCode: '597'),
    CountryDialCode(isoCode: 'SE', name: 'Sweden', dialCode: '46'),
    CountryDialCode(isoCode: 'CH', name: 'Switzerland', dialCode: '41'),
    CountryDialCode(isoCode: 'SY', name: 'Syria', dialCode: '963'),
    CountryDialCode(isoCode: 'TW', name: 'Taiwan', dialCode: '886'),
    CountryDialCode(isoCode: 'TJ', name: 'Tajikistan', dialCode: '992'),
    CountryDialCode(isoCode: 'TZ', name: 'Tanzania', dialCode: '255'),
    CountryDialCode(isoCode: 'TH', name: 'Thailand', dialCode: '66'),
    CountryDialCode(isoCode: 'TG', name: 'Togo', dialCode: '228'),
    CountryDialCode(isoCode: 'TN', name: 'Tunisia', dialCode: '216'),
    CountryDialCode(isoCode: 'TR', name: 'Turkey', dialCode: '90'),
    CountryDialCode(isoCode: 'TM', name: 'Turkmenistan', dialCode: '993'),
    CountryDialCode(isoCode: 'UG', name: 'Uganda', dialCode: '256'),
    CountryDialCode(isoCode: 'UA', name: 'Ukraine', dialCode: '380'),
    CountryDialCode(isoCode: 'AE', name: 'United Arab Emirates', dialCode: '971'),
    CountryDialCode(isoCode: 'GB', name: 'United Kingdom', dialCode: '44'),
    CountryDialCode(isoCode: 'US', name: 'United States', dialCode: '1'),
    CountryDialCode(isoCode: 'UY', name: 'Uruguay', dialCode: '598'),
    CountryDialCode(isoCode: 'UZ', name: 'Uzbekistan', dialCode: '998'),
    CountryDialCode(isoCode: 'VE', name: 'Venezuela', dialCode: '58'),
    CountryDialCode(isoCode: 'VN', name: 'Vietnam', dialCode: '84'),
    CountryDialCode(isoCode: 'YE', name: 'Yemen', dialCode: '967'),
    CountryDialCode(isoCode: 'ZM', name: 'Zambia', dialCode: '260'),
    CountryDialCode(isoCode: 'ZW', name: 'Zimbabwe', dialCode: '263'),
  ];
}
