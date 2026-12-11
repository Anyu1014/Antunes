import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

const root = process.argv[2] || resolve(import.meta.dirname, '../..');
const read = path => readFileSync(resolve(root, 'Sources/Kumone', path), 'utf8');
const page = read('Features/Detail/GradientCollectionPage.swift');
const playlist = read('Features/Detail/PlaylistDetailView.swift');
const phone = read('Features/IOSMainWindow.swift');
const tablet = read('Features/MainWindow.swift');
const player = read('Core/Player/PlayerServiceIOS.swift');
const carPlay = read('Core/CarPlay/CarPlayConnector.swift');
const coverToolbar = page.slice(page.indexOf('.toolbar {'), page.indexOf('ToolbarItemGroup(placement: .topBarTrailing)'));
const fm = player.slice(player.indexOf('// MARK: - Personal FM'), player.indexOf('// MARK: - Advancing'));
const checks = [
    ['Cover Flow owns one visible title',
        /if !\(showsGradient && isLandscape && gradientStyle == \.coverFlow\) \{\s*ToolbarItem\(placement: \.principal\)/.test(playlist)
        && /if showsCoverFlow \{\s*ToolbarItem\(placement: \.principal\)/.test(coverToolbar)
        && !coverToolbar.includes('.opacity(')],
    ['Cover Flow ignores artwork palette, including when empty',
        /landscapeLeftWidth != nil && style == \.coverFlow && portraitSquareCover/.test(page)
        && /showsCoverFlow \|\| !hasPalette \? nil/.test(page)
        && /showsCoverFlow \? \(systemColorScheme == \.dark \? Color.black : Color.white\)/.test(page)
        && page.includes('.environment(\\.colorScheme, artworkColorScheme ?? systemColorScheme)')],
    ['Only the visible Cover Flow silences ambient tint',
        page.includes('.preference(key: CoverFlowSurfacePreference.self, value: showsCoverFlow)')
        && [phone, tablet].every(shell => /overlayPreferenceValue\(CoverFlowSurfacePreference.self[^\n]*isCoverFlow in\s*if settings.showMainWindowAmbientBackground && !isCoverFlow/.test(shell))
        && /if activeTab != tab \{ \$0 = false \}/.test(phone)],
    ['All iOS radio entries use ordinary current-account audio priority',
        /#if os\(iOS\)\s*\/\/[^\n]*\n\s*fmPrefersCurrentOfficial = preferCurrentOfficial \?\? true/.test(fm)
        && !carPlay.includes('startFM(preferCurrentOfficial: false)')
        && player.includes('guard context.kind != .fm else { return startFM() }')
        && /\.map \{ \$0.preferringActiveOfficial\(fmPrefersCurrentOfficial\) \}/.test(fm)],
    ['Radio still fetches its own list and passes tracks to the shared resolver',
        fm.includes('RecommendationSongLists.load(platform, roaming: true)')
        && fm.includes('QishuiMusicAPI.shared.feedPage(state, played: played)')
        && fm.includes('fetchNextFMTracks(for: request, platform: radioPlatform ?? AccountStore.shared.activePlatform)')
        && /let track = fmUpcoming.removeFirst\(\)[\s\S]*startPlaying\(track\)/.test(fm)
        && player.includes('activeOfficialPlatform(for: track, mode: mode)')
        && player.includes('guard track.preferActiveOfficial, mode.allowsOfficial')],
];

for (const [name, passed] of checks) console.log(`${passed ? 'PASS' : 'FAIL'}: ${name}`);
if (checks.some(([, passed]) => !passed)) process.exitCode = 1;
