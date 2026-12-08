import 'package:beamdisc/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('server addresses', () {
    expect(BeamDiscApi.parseAddress('192.168.1.5').toString(), 'http://192.168.1.5:18080/');
    expect(BeamDiscApi.parseAddress(' nas:9000 ').toString(), 'http://nas:9000/');
    expect(BeamDiscApi.parseAddress('https://discs.example').toString(), 'https://discs.example:18080/');
    expect(() => BeamDiscApi.parseAddress('ftp://x'), throwsFormatException);
    expect(() => BeamDiscApi.parseAddress(''), throwsFormatException);
  });

  test('disc json', () {
    final d = Disc.fromJson({
      'id': 'abc', 'title': 'T', 'library': 0, 'path': 'T', 'source': 'folder',
      'kind': 'bluray', 'size': null, 'added': 0, 'image': '/api/v1/discs/abc/image.iso',
    });
    expect(d.kind, DiscKind.bluray);
    expect(d.isFolder, true);
    expect(BeamDiscApi(Uri.parse('http://h:1/'), null).imageUrl(d), 'http://h:1/api/v1/discs/abc/image.iso');
  });
}
