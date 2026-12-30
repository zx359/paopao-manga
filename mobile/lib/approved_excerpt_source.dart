import 'licensed_excerpt.dart';
import 'manga.dart';

/// Held research adapter. The publisher's original asset bytes could not be
/// matched to the repost; this release must not expose or request these pages.
class ApprovedExcerptSource implements MangaSource {
  const ApprovedExcerptSource();

  static const appIntegrationStatus = 'hold_pending_publisher_asset_match';

  @override
  String get id => approvedExcerptSourceId;
  @override
  String get name => '日本原创授权试读';

  String get creator => approvedExcerptCreator;
  String get attribution => approvedExcerptAttribution;
  String get license => approvedExcerptLicense;
  String get licenseUrl => approvedExcerptLicenseUrl;
  String get evidenceUrl => approvedExcerptEvidenceUrl;
  String get sourceUrl => approvedExcerptSourceUrl;
  String get scopeNotice => approvedExcerptScopeNotice;
  String get provenanceNote => approvedExcerptProvenanceNote;
  bool get isCompleteChapter => false;
  bool get countsTowardFullChapterMvp => false;

  @override
  Future<List<Comic>> comics() async => const [];

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    throw StateError('日本原创片段暂缓接入');
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    throw StateError('日本原创片段暂缓接入');
  }
}
