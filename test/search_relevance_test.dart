// Tes peringkat relevansi hasil pencarian (rankTitlesByRelevance).
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/provider_helpers.dart';

Title _t(
  String title, {
  int? year,
  double? rating,
  String provider = 'moviebox',
}) {
  return Title(
    provider: provider,
    subjectId: title,
    mediaType: MediaType.movie,
    title: title,
    releaseYear: year,
    imdbRating: rating,
  );
}

void main() {
  group('rankTitlesByRelevance', () {
    test('judul persis sama di atas, lalu awalan, lalu mengandung', () {
      final ranked = rankTitlesByRelevance([
        _t('The Avengers: Age of Ultron'),
        _t('Avengers Assemble'),
        _t('Avengers'),
        _t('Captain America: The First Avenger'),
      ], 'Avengers');
      expect(ranked.first.title, 'Avengers');
      expect(ranked[1].title, 'Avengers Assemble');
      expect(ranked.last.title, 'Captain America: The First Avenger');
    });

    test('semua kata query mengalahkan tumpang tindih sebagian', () {
      final ranked = rankTitlesByRelevance([
        _t('Iron Fist'),
        _t('The Man from Iron'),
        _t('Iron Man 3'),
      ], 'iron man');
      expect(ranked.first.title, 'Iron Man 3');
    });

    test('token tahun menaikkan judul dengan tahun rilis sama', () {
      final ranked = rankTitlesByRelevance([
        _t('Dune', year: 1984, rating: 6.3),
        _t('Dune', year: 2021, rating: 8.0, provider: '4khdhub'),
      ], 'dune 1984');
      expect(ranked.first.releaseYear, 1984);
    });

    test('salah ketik ringan tetap menemukan judulnya', () {
      final ranked = rankTitlesByRelevance([
        _t('Interstellar'),
        _t('Inception'),
        _t('Internal Affairs'),
      ], 'interstelar');
      expect(ranked.first.title, 'Interstellar');
    });

    test('seri dipecahkan rating lalu tahun terbaru', () {
      final ranked = rankTitlesByRelevance([
        _t('Thor', year: 2011, rating: 7.0),
        _t('Thor: Ragnarok', year: 2017, rating: 7.9),
        _t('Thor: The Dark World', year: 2013, rating: 6.8),
      ], 'thor');
      // Judul persis tetap pertama; sisanya urut rating.
      expect(ranked.first.title, 'Thor');
      expect(ranked[1].title, 'Thor: Ragnarok');
    });

    test('tanda baca dan diakritik dinormalisasi', () {
      final ranked = rankTitlesByRelevance([
        _t('Amélie'),
        _t('Amelia'),
      ], 'amelie');
      expect(ranked.first.title, 'Amélie');
    });
  });
}
