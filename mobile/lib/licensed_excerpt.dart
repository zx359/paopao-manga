/// Research metadata from data-contract/japanese-original-review.json.
/// appIntegrationStatus=hold_pending_publisher_asset_match: these four repost
/// JPEGs are not enabled for this app release or its disk cache.
class LicensedExcerptPage {
  const LicensedExcerptPage(this.url, this.bytes, this.sha256);

  final String url;
  final int bytes;
  final String sha256;
}

const approvedExcerptSourceId = 'japanese-original-excerpt';
const approvedExcerptComicId = 'saint-young-men-opening-four-pages';
const approvedExcerptChapterId = 'chapter-1-opening-four-pages';
const approvedExcerptTitle = '聖☆おにいさん';
const approvedExcerptCreator = '中村光';
const approvedExcerptChapterTitle = '第1話「ブッダの休日」冒頭4ページ（試し読み）';
const approvedExcerptScopeNotice = '仅4页试读，非完整章节';
const approvedExcerptLicense = 'CC BY-ND 2.1 JP';
const approvedExcerptLicenseUrl =
    'https://creativecommons.org/licenses/by-nd/2.1/jp/';
const approvedExcerptEvidenceUrl =
    'https://creativecommons.jp/2013/09/26/saint023/';
const approvedExcerptSourceUrl = 'https://henteko.net/post/saint-young-men-1/';
const approvedExcerptAttribution =
    '『聖☆おにいさん』第1話「ブッダの休日」冒頭4ページ / 中村光 / CC BY-ND 2.1 JP';
const approvedExcerptProvenanceNote = '出版社原始文件目前不可取得，转载图与原始文件的逐字节一致性尚未核实。';

const approvedExcerptPages = <LicensedExcerptPage>[
  LicensedExcerptPage(
    'https://henteko.net/wp-content/uploads/2020/10/sym001_p01.jpg',
    409447,
    '3f6d260341da7bcfd396dc378498fbde65901c6fed24c62874891de6f884171b',
  ),
  LicensedExcerptPage(
    'https://henteko.net/wp-content/uploads/2020/10/sym001_p02.jpg',
    359243,
    '0300cfffdb3b28b4d81e6b3f1d0f75d7f2b86cf6477f49566db328f1be243b35',
  ),
  LicensedExcerptPage(
    'https://henteko.net/wp-content/uploads/2020/10/sym001_p03.jpg',
    360440,
    '5c1df0a47147bd1eddb76672d036c6e4b9642e42a5d56a790a85bbe73ba0256c',
  ),
  LicensedExcerptPage(
    'https://henteko.net/wp-content/uploads/2020/10/sym001_p04.jpg',
    340678,
    '2fc4c7ca10c0de605d49f3851e51577c9cb43abb69c750df6ac974aef55e3baa',
  ),
];

LicensedExcerptPage? approvedExcerptPageFor(String url) {
  for (final page in approvedExcerptPages) {
    if (page.url == url) return page;
  }
  return null;
}
