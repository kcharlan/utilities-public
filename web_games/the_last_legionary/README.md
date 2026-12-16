# The Last Legionary

Double-click **index.html** to play offline in Chrome on a computer with a keyboard and WebGL 2. Keep the game files together. All duels use the character and motion assets credited below.

## Training and fighter inspection

Open **Outpost Nine.html** to jump directly into Training. Choose a rank and launch the duel. It leaves your campaign checkpoint intact. You can also reach this fight from the main Training menu or play it as campaign stage one.

Every duel uses two skinned fighters. All seven fighters have distinct facial scans and body shapes. Their 22-bone rigs blend captured movement into the ready stance, jab and kick. The combat solver controls contact timing, blocking, jumping, the other strikes and recovery. The camera pulls back during jumps. Sculpted closed gloves turn with the forearm. Clothing creases and stitched panels follow the body, with fitted wrist, shoulder and shin armor. See the [fighter close-up](glove-detail.jpg).

Click **Pause** or press **P** during a duel or flight to freeze the action. Press **1** to focus on the player or **2** to focus on the active rival. Duels frame the face at 5×. Flight automatically adjusts for hull size and distance. Use the mouse wheel or **+ / −** to zoom up to 5×. Drag or use the arrow keys to pan. **0** resets the view and **H** hides or restores the inspection controls. Press **P** to resume or **Esc** for the pause menu.

Use the arrow keys and Enter or click a menu item. Esc pauses the action. Music starts on the first click or key press. M toggles music and N toggles effects, including during play. The title and pause screens also have audio and fullscreen buttons. The browser remembers both audio settings.

| Mode | Controls |
| --- | --- |
| Duel | A and D move, W jumps, J punches, K kicks, U uppercuts, I sweeps, hold L to block |
| Starfighter | WASD steers, hold Space to fire, Shift rolls |
| Both | Arrow keys also move. F uses a charged ability |

In a duel, close the gap, land a punch and follow with a kick for a damage bonus. Block during the warning or jump to avoid attacks. In flight, lead the target slightly. A roll protects you for half a second and recharges in two seconds.

Land each hit within 660 ms of the last for a 55% bonus on the finishing hit. A miss or a block interrupts your sequence.

| Keys | Combo |
| --- | --- |
| J K | Punch and kick |
| J J U | Skybreaker |
| J I K | Fault Line |
| I U | Rising Tide |

Sweep to interrupt a wind-up. Uppercuts work best at close range. On higher ranks, vary the rhythm and mix in a third attack to avoid a deflection.

Watch the gold gauge beneath your health. In duels, land hits or block attacks to charge **Nova strike**. Press F when ready to lunge forward and break a guard with a powerful kick. In flight, land seven hits to charge **Pulse**. Press F to clear incoming shots and damage the current target.

The [six ship designs](fleet.png) include a swept-wing Slipstream runner and compact capital ship escorts. Compare the [patrol](patrol.jpg), [escort](interceptor.jpg), [gate runner](runner.jpg) and [Bastion](carrier-detail.jpg) in paused flight. Both capital ships have glazed bridges, and the Bastion has painted flight decks. The targeting brackets turn green when you're lined up. Allow for the time it takes your shots to travel. Two escort fighters guard the jump gate before the Dreadnought moves in. The Dreadnought alternates horizontal and vertical volleys and speeds up below half health. Voss mixes punches and kicks and shortens his wind-up below half health.

### Duel contact

Strikes adjust to the distance between fighters. Jabs turn the head, body kicks fold the torso, uppercuts lift the chin and sweeps take the lead foot out of stance. Hold **L** for a braced guard or time it for a parry. The guard automatically lowers against sweeps. See a [jab](jab.jpg), [kick](front-kick.jpg) and [perfect block](parry.jpg).

Either fighter deals **20% extra damage** for stopping an attack during its wind-up. A perfect block’s 50% counter bonus takes priority and the two bonuses never stack. When both hits land in the same simulation step, each deals full damage with no counter bonus. A double knockout means a rematch. Missing a kick, uppercut or Nova strike adds 120 ms to recovery.

Watch for **Momentum** when Warden Sol or Marshal Voss throws a kick or uppercut. In the last 80 ms before impact, a jab still deals normal damage but only halves the force of the incoming blow. Use a sweep, kick, uppercut or Nova strike to stop it.

### Arena scenery

Each duel uses a stage-specific deck and 3D structures in front of the existing skyline. [Frostline](frostline.jpg) has windblown snow, [Iron Tide](iron-tide.jpg) has furnace vents and drifting embers, and [Night Signal](night-signal.jpg) has rain and moving reflections. The camera tracks the fighters across the foreground while distant terrain shifts more slowly. Pausing also freezes atmospheric effects. Reduced motion settings suppress weather movement and sky tracking.

## Choose your rank

Choose a rank for a new campaign or after selecting a training stage. The campaign remembers its rank when you continue or retry. Older checkpoints load on Legionary. Training leaves the campaign checkpoint alone.

| Rank | Target challenge | Enemy health | Enemy damage | Shield hits |
| --- | ---: | ---: | ---: | ---: |
| Legionary (easy) | 1× | 100% | 100% | 0 |
| Optio (medium) | 2× | 135% | 130% | 3 |
| Centurion (hard) | 4× | 180% | 165% | 6 |

The challenge factors describe the intended overall difficulty. Your tactics affect how hard each fight feels. Higher ranks read repeated moves and repeated punch-kick cycles. Vary your timing or use Nova Strike to break their guard. Press L during the last 150 ms before impact to parry. Release it and land a normal strike within 0.6 seconds for a 50% counter bonus.

In Orbital Pursuit the four wingmen wait behind the leader. Each surviving pilot banks forward in turn. Fire when the targeting brackets appear. Each shield diamond absorbs one hit. The shield fractures, changes from blue to amber to red and fades when depleted. Pulse clears hostile fire and delivers seven times your current shot damage, including Overdrive and Surge. Each shield diamond absorbs one point, and the rest hits the hull. The readout shows how much shield and hull the target lost. Higher ranks can break left or right to evade your sights.

### Flight effects

Blue fire comes from your ship. Incoming rounds have orange cores and tapered trails. A shield hit sends a ripple from the point of contact. Hull hits throw off hot metal, and damaged ships vent glowing fragments. Use **P** to freeze the action. See the [Bastion shield](shield-hit.jpg), [Pulse](pulse.jpg) and [ship breakup](breakup.jpg).

## Music

The opening anthem and all twelve stage themes play offline. Each encounter has its own music. Boss themes gain speed and percussion at the second phase. Resume picks up the score where you paused. The included anthem-preview.wav is a short recording of the title theme.

## Campaign

Every route has four duels and four flights. Start with Outpost Nine and Orbital Pursuit. Choose a pair of missions for each of the next two chapters. Finish with the Dreadnought in The Blockade and Voss in Last Reckoning.

| Stages | Flight | Duel |
| --- | --- | --- |
| 3–4 | The Shard Belt. Dodge or roll past six marked asteroids. | Frostline. Sweep under Sera Vale’s counter. |
| 3–4 | Convoy Run. Fly into the red drone rings to keep at least one freighter alive. | Iron Tide. Interrupt Drax Orin’s slow uppercuts. |
| 5–6 | Slipstream. Fly through four cyan gates. Missed gates repeat. | Night Signal. Pursue the Phantom after each retreat. |
| 5–6 | Crown Station. Break through the escorts and destroy the Bastion. | The Gilded Vault. Warden Sol drops his guard and rushes at half health. |

At Crown Station, engage the Bastion directly. Roll when its beacon flashes red. At two-thirds and one-third hull, the Bastion withdraws and launches two fighters. Watch the reserve hull bar while fighting them. Repairs stop once you destroy both. Each wave allows up to six seconds of repairs. Legionary has no repairs. Optio restores up to 5% of maximum hull or one boosted shot’s worth, whichever is greater. Centurion uses 10% or two boosted shots. Repairs cannot trigger another wave.

In each flight mission, destroy the marked opponent as well as completing the objective. You can finish the objective after the opponent falls.

Under your charge gauge, the crosshair shows bonus damage, the shield shows extra maximum health, the chevrons show movement and attack speed, and the bolt marks Hot start until your first special. A gold clock marks a temporary bonus. The number after × counts permanent copies. Percentages include the temporary bonus, so two Overdrives and Surge show ×2 and +76%. Pause to see each source by name.

The final victory screen shows your rank, remaining health and upgrades while the closing theme plays. Select Main menu when you’re ready to leave.

The Stage clear screen lists your permanent gear and marks the previous boost as expired. Compare the Equipped row with each option to see your next stage’s totals. Damage and speed start at 100%. Max HP includes all armor. Charge is the starting amount for Pulse or Nova strike. Highlighted arrows mark improvements.

Stages 1, 2 and 7 award permanent upgrades for the run. Stages 3 through 6 grant one boost that lasts through the next stage and its retries. Health refills between stages. Training opens all twelve encounters with standard gear.

The browser keeps one checkpoint locally at launch and after each power-up selection. Until you launch a branch, Continue returns to the fork. Existing mission checkpoints resume that encounter, including mid-chapter duels. Older route menus reopen at the corresponding chapter choice. Start a new run or use Training to see the new missions from a late save. Use the same browser, profile and file path to continue. Private browsing or blocked storage can prevent saves. Completing the campaign clears the checkpoint.

File storage varies by browser and may be separate for each file URL. The HTTP version shares storage across paths on the same origin (scheme, host and port). Switching between file and HTTP, or between localhost and a numeric address, can leave you with a different checkpoint and audio settings.

## Development

The included game.js bundle runs without npm. Edit src/main.js for gameplay and input, src/campaign.js for routes and rewards, src/missions.js for flight objectives, src/pulse.js for Pulse visuals, src/tactics.js for rank balance and combat, src/world.js for rendering, src/inspect.js for paused inspection, src/fighters.js, src/equipment.js, src/gloves.js, src/flight.js and src/shipFinish.js for models and animation, src/audio.js for the synthesized score and effects, and style.css for the interface. Run npm ci to restore development dependencies and npm run build to rebuild. Run npm test for the tactics tests and full browser suite using installed Google Chrome. The test advances animation frames and drives the real game with keyboard events.

Read the [credits and licenses](CREDITS.txt) in the project or scroll down in **Controls** to read them with the full notices offline. [Runtime dependencies](VERSIONS.md) records the font and Three.js sources and hashes.

## Validation

For a standalone copy, install Node.js with npm and Google Chrome. From the game directory run

```sh
unset FX_PREVIEW && npm ci && npm run build && npm test
```

The build bundles the checked-in assets and notices. The tests rebuild the game and exercise the rules and offline Chrome flows. Keep the rebuilt `game.js` with the source changes.

For a repository release, also install Git and keep the repository's `../../tools` directory available. From the same built game directory run

```sh
npm run test:release
```

This required repository check installs the game from a temporary main branch, compares the runtime and runs the Chrome flows over loopback HTTP. From the repository root also run

```sh
node --test tools/tests/deploy_web_game.test.mjs tools/tests/deploy_rps_screen.test.mjs
```

See the [local installation and rollback guide](../../docs/local_deployment_sync.md#the-last-legionary-static-game-deployment) for the committed game.

## Optional asset regeneration

Normal builds and tests use the supplied assets. Run the converters below only when updating those assets. Start in the game directory after `npm ci`. Some converters need macOS tools, network access or separate source downloads.

### Starfighters

The [Legionary](player-model.jpg), [Patrol](patrol-model.jpg), [Carrier Escort](wingman-model.jpg) and [Gate Runner](runner-model.jpg) use the same metal maps and baked shading as the capital ships. Each has a pilot behind tinted glazing, paired rotating fans and segmented exhausts. In flight, press P and use 1 for the [player ship](player-detail.jpg) or 2 for the current opponent. Zooming restores fine parts on distant formation ships.

The hulls use src/legionaryShip.js, src/rivalWings.js, src/starCabin.js and src/starDrives.js. Rebuild fighter shading with `node tools/bake-hulls.cjs player patrol wingman runner` before running `npm test`. For a studio preview run `node tools/capital-preview.cjs player -.36 player-model.jpg .3`. The same command accepts patrol, wingman and runner as the first argument.

### Capital ship models

Compare the [Bastion](bastion-model.jpg) and [Dreadnought](dreadnought.jpg) studio views with the [carrier](carrier-detail.jpg) and [battleship](dreadnought-detail.jpg) in flight. The custom Three.js hulls live in src/bastion.js and src/dreadnought.js. Both use src/capitalKit.js for smooth hull sections, material batches and baked shading. Distant ships hide fine hardware during escort waves. Zooming in restores it.

The [Kenney hardware credits and converter](assets/capital/parts/README.md) cover the satellite receivers and ducts. The bundled 2048 × 2048 plate and surface maps use Rob Tuytel’s [Blue Metal Plate](https://polyhaven.com/a/blue_metal_plate) and [Rusty Metal 02](https://polyhaven.com/a/rusty_metal_02) from Poly Haven under [CC0](https://polyhaven.com/license). The converter combines the photographed variations with generated panel borders, fasteners and vents. Regenerate them with `node tools/hull-textures.mjs` using an internet connection.

After editing the geometry, run `node tools/bake-hulls.cjs` before `npm test` to refresh the per-vertex shading from 48 directions. For standalone Chrome previews use `node tools/capital-preview.cjs bastion .37 bastion-model.jpg .48` and `node tools/capital-preview.cjs dreadnought .31 dreadnought.jpg .32`. These isolated renders use studio lighting. The game uses the mission lighting and active effects.

### Fighter assets

- [MakeHuman core assets](assets/human/SOURCE.md) supply seven adult body shapes and skin weights under CC0. The converter and bundled body data work independently of the MakeHuman application.
- [Infinite, 3D Head Scan](assets/faces/CREDITS.md) by Lee Perry-Smith, Infinite-Realities, based on work at www.triplegangers.com, is licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The Legionary adapts this scan with reshaped features, different coloring, eyes, hair and facial hair. See [license notice](assets/faces/LeePerrySmith_License.txt).
- The six opponents each use a different scan from [Digital Reality Lab’s HSRD-100](assets/newscans/CREDITS.md), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Run `node tools/face-preview.cjs` to refresh the [roster preview](assets/faces/preview.png).
- The [motion samples](assets/motion/README.md) are from the Carnegie Mellon University Graphics Lab Motion Capture Database, created with funding from NSF EIA-0196217. We adapted clips 17_10, 79_08 and 144_05 to the game’s coordinate system, rig and contact times.
- [Denim Fabric 03](https://polyhaven.com/a/denim_fabric_03) from Poly Haven, credited to Rico Cilliers and colormass, supplies the CC0 twill normal map for the suits. The JPEG in assets/uniform has identifying metadata removed without recompression. Regenerate its data URL from the sanitized bytes before rebuilding the bundle.

The 3D geometry, motion samples and textures are bundled into game.js for offline use. See src/outpost.js for skinning and retargeting, src/faceModel.js and src/rosterFaces.js for the adapted heads and src/motion.js for clip interpolation.

Fonts are Barlow Condensed and Rajdhani. Font and Three.js licenses are included alongside the files.
