import assert from 'node:assert/strict';
import test from 'node:test';
import { movieTitle } from './titles.js';

test('scene codes become readable titles without cast or encoding', () => {
  assert.equal(movieTitle('t7/Angela White/TheElectraComplex_s01_AngelaWhite_CharlesDera_1080p_h264.mp4'), 'The Electra Complex');
  assert.equal(movieTitle('t7/Aaliyah Love/TheIntervention_s01_DerrickPierce_AaliyahLove_1080p.mp4'), 'The Intervention');
  assert.equal(movieTitle('t7/Addison Vodka/MyStepDaddyIsMyNumber1Fan_s01_FilthyRich_AddisonVodka_1080p_h264.mp4'), 'My Step Daddy Is My Number 1 Fan');
  assert.equal(movieTitle('t7/Liz Jordan/HelpYourStepSisterOut-S16E11_s01_LizJordan_1080p_h264.mp4'), 'Help Your Step Sister Out');
  assert.equal(movieTitle('t7/Lena Paul/LenaPaulAndLilyLoveMeetTheDoctor_s01_LenaPaul_LilyLove_1080p_h264.mp4'), 'Lena Paul And Lily Love Meet The Doctor');
  assert.equal(movieTitle('t7/Chanel Preston/Mistress/Mistress-ChanelPreston_s01_ChanelPreston_JaySmooth_1080p_h264.mp4'), 'Mistress, Scene 1');
});

test('film folders supply the title and scenes are numbered', () => {
  assert.equal(movieTitle('t7/Aaliyah Love/My Son Banged My Wife 4/MySonBangedMyWife4-Scene2_s02_AaliyahLove_LucasFrost_1080p_h264.mp4'), 'My Son Banged My Wife 4, Scene 2');
  assert.equal(movieTitle('t7/Tiffany Watson/The Will/TheWillPartOne_s01_AaliyahLove_TiffanyWatson_1080p_h264.mp4'), 'The Will, Part 1');
  assert.equal(movieTitle('t7/Ensemble Cast/Love Emergency/LOVEEMERGENCY_s05_TommyPistol_SavannahSixx_1080p_h264.mp4'), 'Love Emergency, Scene 5');
  assert.equal(movieTitle('t7/Katrina Colt/VisitingMyAnalIn-Laws-KatrinaColtNicoleDoshiSethGamble_s04_SethGamble_NicoleDoshi_1080p_h264.mp4'), 'Visiting My Anal In-Laws, Scene 4');
  assert.equal(movieTitle('t7/Ensemble Cast/Filling Up The Babysitter 3/FillingUpTheBabysitter3-AftenOpal_s01_TommyPistol_AftenOpal_1080p_h264.mp4'), 'Filling Up The Babysitter 3, Scene 1');
});

test('site tails and performer prefixes are removed', () => {
  assert.equal(movieTitle('t7/Naomi Swann/Naomi Swann - Secret Plans to Date Step-Daddy Porn Video - Prima.mp4'), 'Secret Plans to Date Step-Daddy');
  assert.equal(movieTitle('t7/Riley Reid/Riley Reid - Anything for StepDaddy Porn Video - Primal Fetish P.mp4'), 'Anything for StepDaddy');
  assert.equal(movieTitle('t7/Unidentified Performers/Model TV/Model TV - Super Horny Office.mp4'), 'Super Horny Office');
  assert.equal(movieTitle('t7/Alix Lynx/Superhero Parodies/Supergirl Falls to the God of War XXX - Alix Lynx Porn Video - P.mp4'), 'Supergirl Falls to the God of War');
  assert.equal(movieTitle('Candy Glitter/Femdom POV/Can You Quit Porn [HD].mp4'), 'Can You Quit Porn');
  assert.equal(movieTitle('Rene/Ass Worship/Photographing Step-Sis [720p].mp4'), 'Photographing Step-Sis');
});

test('generic studio files are named after their series', () => {
  assert.equal(movieTitle('t7/Unidentified Performers/Digital Playground - DeWitcher/DigitalPlayground-08.mp4'), 'DeWitcher, Episode 8');
  assert.equal(movieTitle('t7/Unidentified Performers/Digital Playground - Our Happy Home/ep2.mp4'), 'Our Happy Home, Episode 2');
  assert.equal(movieTitle('t7/Unidentified Performers/Digital Playground - Infidelity/site-ma digitalplayground comscene4147501infidelity-scene-05.mp4'), 'Infidelity, Scene 5');
  assert.equal(movieTitle('homewreck/Unidentified Performers/A Love Story - Come Home/missa_alovestorypt2comehome_51941220411m1080.mp4'), 'Come Home, Part 2');
});

test('release codes inside film folders become the folder title with its part', () => {
  assert.equal(movieTitle('seduction/Unidentified Performers/The Cure/missa_thecurept2_51941200728m1080.mp4'), 'The Cure, Part 2');
  assert.equal(movieTitle('seduction/Unidentified Performers/Pushing Boundaries/missa_trustmept4_51941200603m1080.mp4'), 'Pushing Boundaries, Part 4');
  assert.equal(movieTitle('seduction/Unidentified Performers/Insomniac/missa_insomnia1_2_51941180713m1080.mp4'), 'Insomniac, Parts 1-2');
  assert.equal(movieTitle('homewreck/Unidentified Performers/Her or Me/missa_herormept2pt3_51941200714m1080.mp4'), 'Her or Me, Parts 2-3');
  assert.equal(movieTitle('homewreck/Unidentified Performers/A Foreign Exchange/missax_aforeignexchangeep2_51941170712m1080-2.mp4'), 'A Foreign Exchange, Episode 2');
  assert.equal(movieTitle('homewreck/Unidentified Performers/Under the Veil/missa_undertheveilact2_51941m1080_1.mp4'), 'Under the Veil, Act 2');
  assert.equal(movieTitle('homewreck/Unidentified Performers/A Good Man 2/missa_agoodman2_51941240210m4k16.mp4'), 'A Good Man 2');
  assert.equal(movieTitle('seduction/Unidentified Performers/Let Them Talk (2018)/missa_letthemtalk2_51941180405m1080.mp4'), 'Let Them Talk, Part 2');
  assert.equal(movieTitle('homewreck/Unidentified Performers/Evelyn (First Name Only)/My Boss\'s Daughter/missa_homewreckerevelyn_5194120822m1080.mp4'), "My Boss's Daughter");
  assert.equal(movieTitle('homewreck/Unidentified Performers/The Gentleman/thegentleman_dvd.mp4'), 'The Gentleman');
});

test('download and subtitle tags are removed and cut-off names are marked', () => {
  assert.equal(movieTitle('jav/ADN-162-SUBS English subbed A Cock Assault This Married Woman Ho.mp4'), 'ADN-162 A Cock Assault This Married Woman Ho…');
  assert.equal(movieTitle('jav/SSIS-541 4K Unexpected reunion.mp4'), 'SSIS-541 Unexpected reunion');
  assert.equal(movieTitle('jav/English Sub JUQ-203 Married Secretary.mp4'), 'JUQ-203 Married Secretary');
  assert.equal(movieTitle('jav/SSNI-432-SUBS English subbed Im That Scumbag.mp4'), "SSNI-432 I'm That Scumbag");
  assert.equal(movieTitle('hrine/GHKQ-06.mp4'), 'GHKQ-06');
  assert.equal(movieTitle('hrine/TBW-31.mp4 at Streamtape.com.mp4'), 'TBW-31');
  assert.equal(movieTitle('hrine/SpankBang.com_hero+insult+trap_480p.mp4'), 'hero insult trap');
  assert.equal(movieTitle('poison ivy/YTDown_YouTube_Poison-Ivy-Kisses-Bruce-Wayne-HD-Clip_Media_30UeDC9UvsE_001_720p.mp4'), 'Poison Ivy Kisses Bruce Wayne');
});

test('other filenames keep the existing cleanup', () => {
  assert.equal(movieTitle('taboo/missa_thedevilatmydoor_51941201102m1080.mp4'), 'thedevilatmydoor');
  assert.equal(movieTitle('taboo/missa_movienightwithmelody_51941241202m4k16x.mp4'), 'movienightwithmelody');
  assert.equal(movieTitle('jav/JUQ-131 I was swept away.mp4'), 'JUQ-131 I was swept away');
  assert.equal(movieTitle('t7/OL/20250612_132317.mp4'), '20250612 132317');
  assert.equal(movieTitle('xxxsmall/Ebony/Medicine.mp4'), 'Medicine');
});
