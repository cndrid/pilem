/// Resolve film ruangan Nonton Bareng di perangkat peserta sendiri.
///
/// Host hanya membagikan identitas film (judul/tahun/musim/episode +
/// petunjuk internal provider/subjectId). Peserta mencari sumbernya
/// sendiri seperti pencarian manual — alamat stream tidak pernah
/// dikirim lewat server ruangan.
library;

import '../models/catalog.dart';
import 'provider_helpers.dart';
import 'watch_party.dart';

/// Urutkan kandidat hasil pencarian untuk film ruangan: judul sama
/// persis dulu, lalu tahun + tipe cocok, lalu provider sama dengan
/// host (petunjuk internal supaya durasinya sedekat mungkin).
List<Title> rankWatchPartyTitles(
  List<Title> candidates,
  WatchPartyMedia media,
) {
  final wantedTitle = normalizeMatchTitle(media.title);
  int score(Title t) {
    var value = 0;
    final normalized = normalizeMatchTitle(t.title);
    if (normalized == wantedTitle) {
      value += 100;
    } else if (normalized.contains(wantedTitle) ||
        wantedTitle.contains(normalized)) {
      value += 40;
    }
    if (media.year != null && t.releaseYear == media.year) value += 30;
    final wantedType = media.isSeries ? MediaType.series : MediaType.movie;
    if (t.mediaType == wantedType) value += 20;
    if (media.providerHint != null && t.provider == media.providerHint) {
      value += 10;
    }
    return value;
  }

  final sorted = List<Title>.of(candidates)
    ..sort((a, b) => score(b).compareTo(score(a)));
  return sorted;
}

/// Cari + resolve sumber putar [media] lewat katalog perangkat ini.
/// Petunjuk provider + subjectId host dicoba dulu (durasi paling
/// dekat dengan host), lalu pencarian judul. Null bila tidak ketemu —
/// peserta tetap di ruangan dan bisa coba lagi.
Future<PlaybackSource?> resolveWatchPartySource(
  CatalogService catalog,
  WatchPartyMedia media,
) async {
  final attempts = <({Title title, List<Release> releases})>[];

  Future<void> tryTitle(Title title) async {
    try {
      final releases = await catalog.getStreams(
        title.provider,
        title.subjectId,
        season: media.isSeries ? media.season : null,
        episode: media.isSeries ? media.episode : null,
      );
      if (releases.isNotEmpty) {
        attempts.add((title: title, releases: releases));
      }
    } catch (_) {}
  }

  final hint = media.providerHint;
  final subjectId = media.subjectId;
  if (hint != null && subjectId != null && subjectId.isNotEmpty) {
    await tryTitle(
      Title(
        provider: hint,
        subjectId: subjectId,
        mediaType: media.isSeries ? MediaType.series : MediaType.movie,
        title: media.title,
        releaseYear: media.year,
        posterUrl: media.posterUrl,
      ),
    );
  }
  if (attempts.isEmpty) {
    List<Title> results = const [];
    try {
      results = await catalog.searchTitles(media.title);
    } catch (_) {}
    for (final candidate in rankWatchPartyTitles(results, media).take(3)) {
      await tryTitle(candidate);
      if (attempts.isNotEmpty) break;
    }
  }
  if (attempts.isEmpty) return null;

  final attempt = attempts.first;
  final releases = attempt.releases;
  final hinted = hint == null
      ? const <Release>[]
      : releases.where((r) => r.provider == hint).toList();
  final release =
      pickPreferredRelease(hinted.isNotEmpty ? hinted : releases) ??
      releases.first;

  List<SubtitleTrack> subtitles = const [];
  if (!(release.provider == 'moviebox' &&
      (release.resourceId == null || release.resourceId!.isEmpty))) {
    try {
      final raw = await catalog.getSubtitles(
        release.provider,
        attempt.title.subjectId,
        release.resourceId ?? '',
        title: media.title,
        releaseYear: media.year,
        season: media.isSeries ? media.season : null,
        episode: media.isSeries ? media.episode : null,
      );
      subtitles = sortSubtitlesPreferIndonesian(raw);
    } catch (_) {}
  }
  final preferredSub = subtitles.isNotEmpty ? subtitles.first : null;
  final resolved = await catalog.resolvePlaybackSource(
    release,
    quality: release.quality,
    subtitle: preferredSub,
  );
  return PlaybackSource(
    url: resolved.url,
    headers: resolved.headers,
    subtitles: subtitles.isNotEmpty ? subtitles : resolved.subtitles,
    selectedSubtitle: resolved.selectedSubtitle ?? preferredSub,
    maxHeight: resolved.maxHeight,
    isDash: resolved.isDash,
    title: resolved.title.subjectId.isNotEmpty ? resolved.title : attempt.title,
    seasonNumber: media.isSeries ? media.season : resolved.seasonNumber,
    episodeNumber: media.isSeries ? media.episode : resolved.episodeNumber,
    resumePosition: Duration.zero,
    availableReleases: releases,
    activeRelease: release,
  );
}
