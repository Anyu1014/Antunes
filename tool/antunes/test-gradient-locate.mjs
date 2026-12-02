import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import vm from 'node:vm';

const root = process.argv[2] ?? resolve(import.meta.dirname, '../..');
const read = path => readFileSync(resolve(root, path), 'utf8');
const app = read('android/app/src/main/assets/app.js');
const css = read('android/app/src/main/assets/app.css');
const swift = read('Sources/Kumone/Features/Detail/PlaylistDetailView.swift');
const callbacks = new Map();
const rows = [{id: 1}, {id: 2}];
let landscape = false, scrolled = false, cleared = false, closed = false;
const input = {value: 'filtered', blur() {}};
const row = {scrollIntoView({block}) { scrolled = block === 'center'; }};
let markup = '';
const floating = {
  querySelector: () => markup ? {remove() { markup = ''; }} : null,
  insertAdjacentHTML: (_, html) => { markup += html; }
};
const ctx = {
  account: null, loggedIn: false, selecting: false, prefs: {collectionCoverStyle: 'gradient', collectionCoverStyleLandscape: 'gradientFlow'},
  player: {queue: [{id: 2}], index: 0}, listTracks: rows,
  e: String, imageURL: () => '', coverSize: () => 96, cover: () => '', count: String,
  icon: () => '', playlistTrackRow: () => '<div></div>', tracksHTML: () => '<div></div>', empty: () => '',
  back() {}, play() {},
  button: (_, __, cls, label) => '<button class="'+cls+'" aria-label="'+label+'"></button>',
  round: (_, fn, label, cls) => { callbacks.set(label, fn); return '<button class="'+cls+'" aria-label="'+label+'"></button>'; },
  matchMedia: q => ({matches: q.includes('orientation') && landscape}),
  filterPlaylist: q => { cleared = q === ''; },
  $: sel => ({
    '.collection-locator': floating, '#playlist-search input': input,
    '#playlist-search': {classList: {add(name) { closed = name === 'hidden'; }}},
    '.playlist-track[data-track-id="2"]': row
  })[sel]
};
vm.runInNewContext(app.slice(app.indexOf('function playlistLocateButton('), app.indexOf('function filterPlaylist(')), ctx);
const info = {id: 7, name: 'Fixture', trackCount: 2, playCount: 0};
for (const wide of [false, true]) {
  landscape = wide; ctx.player.queue = [{id: 2}];
  const html = ctx.playlistDetails(info, rows);
  assert.match(html, /class="collection-locator"><button class="[^"]*playlist-locate" aria-label="定位当前歌曲"/,
    'member must get a dedicated floating locator in gradient playlists');
  callbacks.get('定位当前歌曲')();
  assert(scrolled && cleared && closed && input.value === '');
  for (const queue of [[{id: 99}], []]) {
    ctx.player.queue = queue;
    assert.doesNotMatch(ctx.playlistDetails(info, rows), /aria-label="定位当前歌曲"/);
  }
}
ctx.player.queue = [{id: 2}];
ctx.updatePlaylistLocator();
assert.match(markup, /定位当前歌曲/);
ctx.updatePlaylistLocator();
assert.equal(markup.match(/定位当前歌曲/g).length, 1);
ctx.player.queue = [{id: 99}]; ctx.updatePlaylistLocator(); assert.equal(markup, '');
assert.doesNotMatch(ctx.gradientCollectionHTML(info, rows, 'album'), /collection-locator/);
ctx.prefs.collectionCoverStyleLandscape = 'classic'; ctx.player.queue = [{id: 2}];
assert.match(ctx.playlistDetails(info, rows), /class="playlist-actions">[\s\S]*定位当前歌曲/);
assert.match(css, /\.collection-locator\{[^}]*position:fixed/);
assert.match(css, /\.collection-locator\{[^}]*--player-top/);
console.log('ANDROID: gradient locator membership, live track changes, clear-search and center; classic unchanged; PASS');
const gradient = swift.slice(swift.indexOf('private func gradientContent('), swift.indexOf('private func leftColumnWidth('));
assert.match(gradient, /\.overlay \{\s*GeometryReader \{ geo in[\s\S]*?currentTrackLocator[\s\S]*?\.bottomTrailing[\s\S]*?\.padding\(\.trailing, 16\)/);
assert.match(gradient, /miniPlayerFrame\.map \{ max\(0, geo\.frame\(in: \.global\)\.maxY - \$0\.minY\) \}/);
assert.match(swift, /trackIDs\.contains\(id\)/);
assert.match(swift, /LocateGlyph\(size: 20, color: Theme\.accent\)\s*\.frame\(width: 38, height: 38\)/);
assert.match(swift, /proxy\.scrollTo\(id, anchor: \.center\)/);
console.log('IOS_STATIC: gradient overlay reuses classic locator, same download size/column and mini-player clearance; PASS');
