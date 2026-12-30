import 'package:flutter_test/flutter_test.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

void main() {
  test('简体关键词的服务端结果保留繁体标题并按来源 ID 去重', () {
    const traditional = Comic(
      id: '42',
      title: '機器人瑪麗',
      sourceId: 'copy-source',
    );
    final results = matchingSearchComics(
      '机器人玛丽',
      const [traditional],
      const [traditional, traditional],
    );
    expect(results, [traditional]);
  });

  test('搜索首批十条给两个在线源各留请求配额', () {
    expect(onlineSearchShare(10, 2), 5);
    expect(onlineSearchShare(5, 1), 5);
    expect(onlineSearchShare(10, 3), 4);
  });

  test('停用来源后不再呈现其在途或已缓存的在线搜索结果', () {
    const enabled = Comic(id: 'one', title: '漫畫', sourceId: 'source-a');
    const disabled = Comic(id: 'two', title: '漫畫', sourceId: 'source-b');
    final results = matchingSearchComics(
      '漫画',
      const [],
      const [enabled, disabled],
      activeSourceIds: {'source-a'},
    );
    expect(results, [enabled]);
  });

  test('保存章节已下架时续读从首章第一页开始', () {
    const chapters = [
      Chapter(id: 'first', title: '第一话', number: 1),
      Chapter(id: 'second', title: '第二话', number: 2),
    ];
    final missing = resumeTarget(chapters, 'removed', 17);
    expect(missing.chapter.id, 'first');
    expect(missing.page, 0);
    final existing = resumeTarget(chapters, 'second', 3);
    expect(existing.chapter.id, 'second');
    expect(existing.page, 3);
  });
}
