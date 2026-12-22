# Zag Containers changes to LiveContainer

This is a modified version of [LiveContainer](https://github.com/LiveContainer/LiveContainer),
licensed under the GNU Affero General Public License v3.0 (see `LICENSE`).
It is the runtime embedded in Zag Store as Zag Containers. Modified by Zag
Store, 18 December 2026 onwards. Upstream base: `5c4900e` (2026-12-11).
All upstream copyright and licence notices are kept.

The commits from 18 to 20 December 2026 (security boundary, fail-closed
memory protection, LiveProcess-only launch, sealed launch copies, IPC
validation, credential isolation) were lost with a temporary checkout and
are carried in `e74d3c5`, which reconstructs the exact Build 83 source state.

| Commit | Date | Change |
| --- | --- | --- |
| `e74d3c5` | 2026-12-21 | Reconstructed Zag runtime: Build 83 source state (WIP checkpoint) |
| `8c8cba0` | 2026-12-21 | Use the Build 73 main-profile migration journal as compiled into Build 83 |
| `3c3da8f` | 2026-12-21 | Build 84: runtime memory measurement and memory-pressure admission |
| `d57da1a` | 2026-12-21 | Build 84: Containers sections, restore, per-app management, glass window chrome |
| `6546fa1` | 2026-12-21 | Build 84: Close All, measured launch timing |
| `41db80e` | 2026-12-21 | Build 85: Containers workspace (design 01), running overview (design 04), workspace style |
| `16c6e61` | 2026-12-21 | Build 85: app home (design 02) and profiles (design 03), last-opened record, backup all, clear all caches |
| `7203735` | 2026-12-21 | Build 85: window controls (05a/05b): title chip, options panel, full-screen pill, snap preview, keyboard avoidance, recovery; dock rail (06a/06b); overview from dock |
| `2d36e01` | 2026-12-21 | Build 85: memory dashboard (design 07), pressure event log, measured guest-start log |
| `9ebc540` | 2026-12-21 | Build 85: parallel seal hashing and overlapped launch-copy inventory (same checks); measured |
| `8503c04` | 2026-12-21 | Build 85: US spelling in favorites hint |
| `48736e0` | 2026-12-21 | Build 85: accessibility text sizes: stacked heroes, buttons and banners; wrapping chips and flow |
| `33ebaec` | 2026-12-22 | Build 86: fix Open crash (window chrome installed before the app view joined the window); library tiles and Manage push the app page; icon tint buffer owned by its context; start-memory reading retries w
| `c3a328b` | 2026-12-22 | Build 86 (WIP): Your Workspace dashboard view; app page pushes Profiles with navigationDestination; hero uses the full-colour Containers artwork |
| `17b56b8` | 2026-12-22 | Build 86: Your Workspace dashboard wired to production; redesigned About Containers with Zag Store's circular X; shared close control for overview and guide; session state uses the dock's minimized rule 
| `95d8801` | 2026-12-22 | Build 87: window bar in single glass capsules at the window edges (no nested glass, no overflow), signature-Z options; direct-manipulation window drag and resize; dock and edge tab follow the finger; Con
| `1ee6fc9` | 2026-12-22 | Build 88: traffic-light window controls and tools capsule (guest icon switches, signature-Z sliders open layout and scale directly), drag surface between groups; dock and edge tab dragged by a UIKit pan 
| `b1cf1c7` | 2026-12-22 | Build 16: LiveProcess deployment target 16.4 (matches the host); Standard-edition Containers message; entitled runtime group accessor for configuration-aware updates |
| `5dacd0f` | 2026-12-22 | Build 16: Picture in Picture for Zag Containers windows, reusing PiPManager (presentation only; options-panel action, automatic PiP setting, restore on return) |
| (this commit) | 2026-12-22 | Build 16 source release: this notice; litehook submodule points at the public Zag fork (`7ecef98`, ZAG-CHANGES.md only) |

Bundled litehook: https://github.com/zagstore/ZagContainers-litehook (MIT, modified; see its ZAG-CHANGES.md).
