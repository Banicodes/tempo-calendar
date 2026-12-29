import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

const _uuid = Uuid();

enum ForestPeriod { day, week, month, year, all }

enum ForestHealthFilter { all, healthy, withered }

class TreeSpecies {
  final String id;
  final String name;
  final String tagline;
  final int costCoins;
  final Color canopyPrimary;
  final Color canopySecondary;
  final Color trunkColor;
  /// 'round' | 'pine' | 'sakura' | 'maple' | 'willow' | 'cypress' | 'lotus' |
  /// 'bonsai' | 'bamboo' | 'cedar' | 'worldtree' | 'palm' | 'cactus' | 'flower' |
  /// 'mushroom' | 'cake' | 'treehouse' | 'celestial' | 'wisteria' | 'baobab' |
  /// 'clover' | 'dandelion' | 'lantern' | 'spooky' | 'fruit' | 'flytrap'
  final String shape;
  /// 'classic' | 'flowers' | 'exotic' | 'fantasy' | 'seasonal'
  final String category;

  const TreeSpecies({
    required this.id,
    required this.name,
    required this.tagline,
    required this.costCoins,
    required this.canopyPrimary,
    required this.canopySecondary,
    required this.trunkColor,
    required this.shape,
    this.category = 'classic',
  });
}

class ForestBiome {
  final String id;
  final String name;
  final String tagline;
  final int costCoins;
  final Color darkTop;
  final Color darkBottom;
  final Color lightTop;
  final Color lightBottom;
  final Color accent;

  const ForestBiome({
    required this.id,
    required this.name,
    required this.tagline,
    required this.costCoins,
    required this.darkTop,
    required this.darkBottom,
    required this.lightTop,
    required this.lightBottom,
    required this.accent,
  });
}

class PlantedTree {
  final String id;
  final String speciesId;
  final String title;
  final String category;
  final int minutes;
  final DateTime plantedAt;
  final bool withered;
  final int coinsEarned;

  const PlantedTree({
    required this.id,
    required this.speciesId,
    required this.title,
    required this.category,
    required this.minutes,
    required this.plantedAt,
    this.withered = false,
    this.coinsEarned = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'species_id': speciesId,
        'title': title,
        'category': category,
        'minutes': minutes,
        'planted_at': plantedAt.toUtc().toIso8601String(),
        'withered': withered,
        'coins_earned': coinsEarned,
      };

  factory PlantedTree.fromJson(Map<String, dynamic> j) => PlantedTree(
        id: (j['id'] ?? _uuid.v4()).toString(),
        speciesId: (j['species_id'] ?? 'oak').toString(),
        title: (j['title'] ?? 'Focus Session').toString(),
        category: (j['category'] ?? 'focus').toString(),
        minutes: ((j['minutes'] as num?)?.toInt() ?? 25).clamp(1, 1440),
        plantedAt: DateTime.tryParse((j['planted_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
        withered: j['withered'] == true,
        coinsEarned: ((j['coins_earned'] as num?)?.toInt() ?? 0).clamp(0, 10000),
      );
}

class ForestStore extends ChangeNotifier {
  ForestStore._();
  static final ForestStore instance = ForestStore._();

  static const _coinsKey = 'tempo_forest_coins_v1';
  static const _unlockedKey = 'tempo_forest_unlocked_v1';
  static const _activeKey = 'tempo_forest_active_species_v1';
  static const _treesKey = 'tempo_forest_trees_v1';
  static const _unlockedBiomesKey = 'tempo_forest_biomes_unlocked_v1';
  static const _activeBiomeKey = 'tempo_forest_biome_active_v1';

  static const List<ForestBiome> biomes = [
    ForestBiome(
      id: 'mossy',
      name: 'Mossy Hollow',
      tagline: 'Lush emerald valley — classic Focus Forest sanctuary.',
      costCoins: 0,
      darkTop: Color(0xFF064E3B),
      darkBottom: Color(0xFF0F172A),
      lightTop: Color(0xFFD1FAE5),
      lightBottom: Color(0xFFECFDF5),
      accent: Color(0xFF10B981),
    ),
    ForestBiome(
      id: 'kyoto',
      name: 'Kyoto Bamboo Mist',
      tagline: 'Soft rose-jade twilight for calm deep study.',
      costCoins: 180,
      darkTop: Color(0xFF3B1D36),
      darkBottom: Color(0xFF111827),
      lightTop: Color(0xFFFCE7F3),
      lightBottom: Color(0xFFFDF2F8),
      accent: Color(0xFFF472B6),
    ),
    ForestBiome(
      id: 'alpine',
      name: 'Alpine Frost Ridge',
      tagline: 'Crisp glacier sky for sharp analytical sprints.',
      costCoins: 280,
      darkTop: Color(0xFF0C4A6E),
      darkBottom: Color(0xFF0F172A),
      lightTop: Color(0xFFE0F2FE),
      lightBottom: Color(0xFFF0F9FF),
      accent: Color(0xFF38BDF8),
    ),
    ForestBiome(
      id: 'reef',
      name: 'Bioluminescent Reef',
      tagline: 'Midnight indigo lagoon glowing with teal aura.',
      costCoins: 420,
      darkTop: Color(0xFF1E1B4B),
      darkBottom: Color(0xFF042F2E),
      lightTop: Color(0xFFE0E7FF),
      lightBottom: Color(0xFFCCFBF1),
      accent: Color(0xFF818CF8),
    ),
    ForestBiome(
      id: 'autumn',
      name: 'Golden Autumn Valley',
      tagline: 'Warm amber harvest sunset for exam marathons.',
      costCoins: 550,
      darkTop: Color(0xFF78350F),
      darkBottom: Color(0xFF1C1917),
      lightTop: Color(0xFFFEF3C7),
      lightBottom: Color(0xFFFFFBEB),
      accent: Color(0xFFF59E0B),
    ),
  ];

  /// Complete 68-species Focus Forest Botanical Encyclopedia (inspired by Forest app's Classic,
  /// Blossom, Exotic, Fantasy, and Seasonal collections — all rendered with original vector art).
  static const List<TreeSpecies> catalog = [
    // ==================== 1. CLASSIC & EVERGREEN (14) ====================
    TreeSpecies(
      id: 'oak',
      name: 'Meadow Oak',
      tagline: 'Classic sturdy canopy for daily sprints.',
      costCoins: 0,
      canopyPrimary: Color(0xFF10B981),
      canopySecondary: Color(0xFF34D399),
      trunkColor: Color(0xFF78350F),
      shape: 'round',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'pine',
      name: 'Alpine Pine',
      tagline: 'Crisp evergreen for focused deep work.',
      costCoins: 0,
      canopyPrimary: Color(0xFF047857),
      canopySecondary: Color(0xFF10B981),
      trunkColor: Color(0xFF5C3A21),
      shape: 'pine',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'birch',
      name: 'Golden Birch',
      tagline: 'Warm sunlit foliage for creative blocks.',
      costCoins: 120,
      canopyPrimary: Color(0xFFF59E0B),
      canopySecondary: Color(0xFFFCD34D),
      trunkColor: Color(0xFFE2E8F0),
      shape: 'round',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'chinese_pine',
      name: 'Chinese Pine',
      tagline: 'Sculpted mountain cloud boughs of serenity.',
      costCoins: 180,
      canopyPrimary: Color(0xFF15803D),
      canopySecondary: Color(0xFF4ADE80),
      trunkColor: Color(0xFF6B3F2D),
      shape: 'bonsai',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'cypress',
      name: 'Azure Cypress',
      tagline: 'Tall Mediterranean spire for steady discipline.',
      costCoins: 240,
      canopyPrimary: Color(0xFF0284C7),
      canopySecondary: Color(0xFF38BDF8),
      trunkColor: Color(0xFF713F12),
      shape: 'cypress',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'bald_cypress',
      name: 'Bald Cypress',
      tagline: 'Copper-green wetlands sentinel.',
      costCoins: 260,
      canopyPrimary: Color(0xFF0D9488),
      canopySecondary: Color(0xFF5EEAD4),
      trunkColor: Color(0xFF78350F),
      shape: 'cypress',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'ginkgo',
      name: 'Golden Ginkgo',
      tagline: 'Radiant fan-leaf gold from autumn boulevards.',
      costCoins: 320,
      canopyPrimary: Color(0xFFEAB308),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF713F12),
      shape: 'round',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'maple',
      name: 'Crimson Maple',
      tagline: 'Fiery autumn leaves for intense exam prep.',
      costCoins: 360,
      canopyPrimary: Color(0xFFEF4444),
      canopySecondary: Color(0xFFFB923C),
      trunkColor: Color(0xFF5C2B29),
      shape: 'maple',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'willow',
      name: 'Weeping Willow',
      tagline: 'Graceful cascading fronds for long sessions.',
      costCoins: 420,
      canopyPrimary: Color(0xFF14B8A6),
      canopySecondary: Color(0xFF5EEAD4),
      trunkColor: Color(0xFF64748B),
      shape: 'willow',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'cattail_willow',
      name: 'Cat-Tail Willow',
      tagline: 'Soft silver-teal riverside catkins.',
      costCoins: 460,
      canopyPrimary: Color(0xFF0EA5E9),
      canopySecondary: Color(0xFFBAE6FD),
      trunkColor: Color(0xFF78350F),
      shape: 'willow',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'baobab',
      name: 'Ancient Baobab',
      tagline: 'Wide savannah trunk holding centuries of focus.',
      costCoins: 520,
      canopyPrimary: Color(0xFF65A30D),
      canopySecondary: Color(0xFFA3E635),
      trunkColor: Color(0xFF92400E),
      shape: 'baobab',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'bonsai',
      name: 'Amber Bonsai',
      tagline: 'Sculpted zen miniature of patience and craft.',
      costCoins: 600,
      canopyPrimary: Color(0xFFD97706),
      canopySecondary: Color(0xFF10B981),
      trunkColor: Color(0xFF78350F),
      shape: 'bonsai',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'bamboo',
      name: 'Chinese Bamboo',
      tagline: 'Resilient fast-growing grove of daily habits.',
      costCoins: 680,
      canopyPrimary: Color(0xFF16A34A),
      canopySecondary: Color(0xFF86EFAC),
      trunkColor: Color(0xFF4ADE80),
      shape: 'bamboo',
      category: 'classic',
    ),
    TreeSpecies(
      id: 'rainbow_eucalyptus',
      name: 'Rainbow Eucalyptus',
      tagline: 'Painted prism bark beneath a lush crown.',
      costCoins: 850,
      canopyPrimary: Color(0xFF10B981),
      canopySecondary: Color(0xFFF472B6),
      trunkColor: Color(0xFF8B5CF6),
      shape: 'baobab',
      category: 'classic',
    ),

    // ==================== 2. BLOSSOMS & FLOWERS (18) ====================
    TreeSpecies(
      id: 'sakura',
      name: 'Cherry Blossom',
      tagline: 'Soft spring sakura petals for calm study flow.',
      costCoins: 240,
      canopyPrimary: Color(0xFFF472B6),
      canopySecondary: Color(0xFFFBCFE8),
      trunkColor: Color(0xFF6B3F2D),
      shape: 'sakura',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'plum_blossom',
      name: 'Plum Blossom',
      tagline: 'Deep magenta winter blooms of perseverance.',
      costCoins: 300,
      canopyPrimary: Color(0xFFDB2777),
      canopySecondary: Color(0xFFF9A8D4),
      trunkColor: Color(0xFF4A2511),
      shape: 'sakura',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'wisteria',
      name: 'Wisteria',
      tagline: 'Dreamy cascading violet blossom curtains.',
      costCoins: 420,
      canopyPrimary: Color(0xFF8B5CF6),
      canopySecondary: Color(0xFFDDD6FE),
      trunkColor: Color(0xFF5B3A29),
      shape: 'wisteria',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'jacaranda',
      name: 'Jacaranda',
      tagline: 'Vivid periwinkle-lavender university blooms.',
      costCoins: 480,
      canopyPrimary: Color(0xFF7C3AED),
      canopySecondary: Color(0xFFC4B5FD),
      trunkColor: Color(0xFF6B3F2D),
      shape: 'sakura',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'golden_trumpet',
      name: 'Golden Trumpet Tree',
      tagline: 'Explosive golden-yellow spring canopy.',
      costCoins: 500,
      canopyPrimary: Color(0xFFFACC15),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF78350F),
      shape: 'sakura',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'sunflower',
      name: 'Sunflower',
      tagline: 'Radiant golden petals always facing the light.',
      costCoins: 220,
      canopyPrimary: Color(0xFFFACC15),
      canopySecondary: Color(0xFF78350F),
      trunkColor: Color(0xFF16A34A),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'rose',
      name: 'Crimson Rose',
      tagline: 'Velvet scarlet bloom for passionate focus.',
      costCoins: 260,
      canopyPrimary: Color(0xFFE11D48),
      canopySecondary: Color(0xFFFB7185),
      trunkColor: Color(0xFF15803D),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'white_rose',
      name: 'White Rose',
      tagline: 'Crisp ivory petals of quiet clarity.',
      costCoins: 280,
      canopyPrimary: Color(0xFFF1F5F9),
      canopySecondary: Color(0xFFCBD5E1),
      trunkColor: Color(0xFF15803D),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'tulip',
      name: 'Spring Tulip',
      tagline: 'Vibrant coral-orange cupped garden bloom.',
      costCoins: 200,
      canopyPrimary: Color(0xFFF97316),
      canopySecondary: Color(0xFFFDBA74),
      trunkColor: Color(0xFF16A34A),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'lavender',
      name: 'Lavender',
      tagline: 'Calming violet spikes for anxiety-free study.',
      costCoins: 220,
      canopyPrimary: Color(0xFFA855F7),
      canopySecondary: Color(0xFFE9D5FF),
      trunkColor: Color(0xFF15803D),
      shape: 'cypress',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'lotus',
      name: 'Crystal Lotus',
      tagline: 'Rare radiant bloom floating on still water.',
      costCoins: 550,
      canopyPrimary: Color(0xFF8B5CF6),
      canopySecondary: Color(0xFFC4B5FD),
      trunkColor: Color(0xFF0F766E),
      shape: 'lotus',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'lily',
      name: 'White Lily',
      tagline: 'Graceful star petals for fresh mornings.',
      costCoins: 260,
      canopyPrimary: Color(0xFFF8FAFC),
      canopySecondary: Color(0xFFFDE047),
      trunkColor: Color(0xFF16A34A),
      shape: 'lotus',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'iris',
      name: 'Purple Iris',
      tagline: 'Royal violet petals kissed with gold.',
      costCoins: 300,
      canopyPrimary: Color(0xFF6366F1),
      canopySecondary: Color(0xFFA5B4FC),
      trunkColor: Color(0xFF15803D),
      shape: 'lotus',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'carnation',
      name: 'Carnation',
      tagline: 'Ruffled pink-coral gratitude blossom.',
      costCoins: 240,
      canopyPrimary: Color(0xFFEC4899),
      canopySecondary: Color(0xFFF9A8D4),
      trunkColor: Color(0xFF16A34A),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'corn_poppy',
      name: 'Corn Poppy',
      tagline: 'Bright scarlet meadow bloom.',
      costCoins: 250,
      canopyPrimary: Color(0xFFDC2626),
      canopySecondary: Color(0xFF1F2937),
      trunkColor: Color(0xFF15803D),
      shape: 'flower',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'dandelion',
      name: 'Dandelion',
      tagline: 'Airy white wish-puff drifting on the breeze.',
      costCoins: 340,
      canopyPrimary: Color(0xFFF8FAFC),
      canopySecondary: Color(0xFFCBD5E1),
      trunkColor: Color(0xFF22C55E),
      shape: 'dandelion',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'bellflower',
      name: 'Bellflower',
      tagline: 'Delicate hanging sky-blue bells.',
      costCoins: 310,
      canopyPrimary: Color(0xFF3B82F6),
      canopySecondary: Color(0xFF93C5FD),
      trunkColor: Color(0xFF15803D),
      shape: 'wisteria',
      category: 'flowers',
    ),
    TreeSpecies(
      id: 'rafflesia',
      name: 'Rafflesia',
      tagline: 'Legendary giant spotted jungle flower.',
      costCoins: 440,
      canopyPrimary: Color(0xFFB91C1C),
      canopySecondary: Color(0xFFFECACA),
      trunkColor: Color(0xFF7F1D1D),
      shape: 'flower',
      category: 'flowers',
    ),

    // ==================== 3. TROPICAL, DESERT & EXOTIC (13) ====================
    TreeSpecies(
      id: 'coconut',
      name: 'Coconut Palm',
      tagline: 'Swaying island fronds for vacation-mode flow.',
      costCoins: 260,
      canopyPrimary: Color(0xFF16A34A),
      canopySecondary: Color(0xFF4ADE80),
      trunkColor: Color(0xFFA16207),
      shape: 'palm',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'banana',
      name: 'Banana Tree',
      tagline: 'Broad emerald leaves with a golden cluster.',
      costCoins: 290,
      canopyPrimary: Color(0xFF22C55E),
      canopySecondary: Color(0xFFFACC15),
      trunkColor: Color(0xFF65A30D),
      shape: 'palm',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'monstera',
      name: 'Monstera',
      tagline: 'Iconic tropical studio desk plant.',
      costCoins: 340,
      canopyPrimary: Color(0xFF059669),
      canopySecondary: Color(0xFF34D399),
      trunkColor: Color(0xFF065F46),
      shape: 'clover',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'cactus',
      name: 'Desert Cactus',
      tagline: 'Resilient saguaro thriving under pressure.',
      costCoins: 220,
      canopyPrimary: Color(0xFF15803D),
      canopySecondary: Color(0xFFF472B6),
      trunkColor: Color(0xFF166534),
      shape: 'cactus',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'ball_cactus',
      name: 'Ball Cactus',
      tagline: 'Plump desert succulent crowned with a bloom.',
      costCoins: 180,
      canopyPrimary: Color(0xFF16A34A),
      canopySecondary: Color(0xFFFACC15),
      trunkColor: Color(0xFF15803D),
      shape: 'cactus',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'bears_paw',
      name: "Bear's Paw",
      tagline: 'Adorable plump succulent paws with ruby tips.',
      costCoins: 420,
      canopyPrimary: Color(0xFF4ADE80),
      canopySecondary: Color(0xFFEF4444),
      trunkColor: Color(0xFF78350F),
      shape: 'clover',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'venus_flytrap',
      name: 'Venus Flytrap',
      tagline: 'Snaps up distractions before they touch you.',
      costCoins: 460,
      canopyPrimary: Color(0xFF22C55E),
      canopySecondary: Color(0xFFEF4444),
      trunkColor: Color(0xFF15803D),
      shape: 'flytrap',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'four_leaf_clover',
      name: 'Four-Leaf Clover',
      tagline: 'Lucky shamrock for exam-day confidence.',
      costCoins: 300,
      canopyPrimary: Color(0xFF10B981),
      canopySecondary: Color(0xFF6EE7B7),
      trunkColor: Color(0xFF15803D),
      shape: 'clover',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'mushroom',
      name: 'Forest Mushroom',
      tagline: 'Classic red-capped woodland toadstool.',
      costCoins: 180,
      canopyPrimary: Color(0xFFEF4444),
      canopySecondary: Color(0xFFFFFFFF),
      trunkColor: Color(0xFFFDE68A),
      shape: 'mushroom',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'ghost_mushroom',
      name: 'Ghost Mushroom',
      tagline: 'Bioluminescent cyan fungi for late-night coding.',
      costCoins: 440,
      canopyPrimary: Color(0xFF06B6D4),
      canopySecondary: Color(0xFFA5F3FC),
      trunkColor: Color(0xFFBAE6FD),
      shape: 'mushroom',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'apple',
      name: 'Apple Tree',
      tagline: 'Orchard canopy heavy with crisp red apples.',
      costCoins: 280,
      canopyPrimary: Color(0xFF16A34A),
      canopySecondary: Color(0xFFEF4444),
      trunkColor: Color(0xFF78350F),
      shape: 'fruit',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'lemon',
      name: 'Lemon Tree',
      tagline: 'Bright Mediterranean citrus burst.',
      costCoins: 260,
      canopyPrimary: Color(0xFF22C55E),
      canopySecondary: Color(0xFFFDE047),
      trunkColor: Color(0xFF78350F),
      shape: 'fruit',
      category: 'exotic',
    ),
    TreeSpecies(
      id: 'tangerine',
      name: 'Tangerine Tree',
      tagline: 'Sweet golden-orange harvest luck.',
      costCoins: 300,
      canopyPrimary: Color(0xFF15803D),
      canopySecondary: Color(0xFFF97316),
      trunkColor: Color(0xFF78350F),
      shape: 'fruit',
      category: 'exotic',
    ),

    // ==================== 4. FANTASY, CELESTIAL & SPIRIT (12) ====================
    TreeSpecies(
      id: 'cedar',
      name: 'Starlight Cedar',
      tagline: 'Midnight indigo boughs glowing with stars.',
      costCoins: 550,
      canopyPrimary: Color(0xFF4F46E5),
      canopySecondary: Color(0xFFA5B4FC),
      trunkColor: Color(0xFF312E81),
      shape: 'cedar',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'starry_tree',
      name: 'Starry Tree',
      tagline: 'Constellation canopy twinkling in deep night.',
      costCoins: 650,
      canopyPrimary: Color(0xFF312E81),
      canopySecondary: Color(0xFFFDE047),
      trunkColor: Color(0xFF1E1B4B),
      shape: 'celestial',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'moon_tree',
      name: 'Moon Tree',
      tagline: 'Silver crescent moon nestled in twilight leaves.',
      costCoins: 700,
      canopyPrimary: Color(0xFF4338CA),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF334155),
      shape: 'celestial',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'celestial_tree',
      name: 'Celestial Tree',
      tagline: 'Cosmic amethyst nebula wrapped in golden rings.',
      costCoins: 820,
      canopyPrimary: Color(0xFF7C3AED),
      canopySecondary: Color(0xFF38BDF8),
      trunkColor: Color(0xFF3B0764),
      shape: 'celestial',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'starburst',
      name: 'Starburst Tree',
      tagline: 'Fan-favorite glowing turquoise-gold burst.',
      costCoins: 780,
      canopyPrimary: Color(0xFF06B6D4),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF0E7490),
      shape: 'worldtree',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'space_tree',
      name: 'Space Tree',
      tagline: 'Orbiting mini planets and stardust trails.',
      costCoins: 880,
      canopyPrimary: Color(0xFF1D4ED8),
      canopySecondary: Color(0xFFF472B6),
      trunkColor: Color(0xFF0F172A),
      shape: 'celestial',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'forest_spirit',
      name: 'Forest Spirit',
      tagline: 'Ethereal emerald guardian of deep work.',
      costCoins: 920,
      canopyPrimary: Color(0xFF34D399),
      canopySecondary: Color(0xFFA7F3D0),
      trunkColor: Color(0xFF065F46),
      shape: 'worldtree',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'water_spirit',
      name: 'Water Spirit',
      tagline: 'Shimmering crystalline aqua droplet spirit.',
      costCoins: 760,
      canopyPrimary: Color(0xFF0EA5E9),
      canopySecondary: Color(0xFFBAE6FD),
      trunkColor: Color(0xFF0369A1),
      shape: 'lotus',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'wishing_tree',
      name: 'Wishing Tree',
      tagline: 'Golden wish ribbons glowing at dusk.',
      costCoins: 740,
      canopyPrimary: Color(0xFFF59E0B),
      canopySecondary: Color(0xFFFECDD3),
      trunkColor: Color(0xFF78350F),
      shape: 'lantern',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'lantern_flower',
      name: 'Lantern Flower',
      tagline: 'Warm glowing paper-lantern blossoms.',
      costCoins: 680,
      canopyPrimary: Color(0xFFF97316),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF15803D),
      shape: 'lantern',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'unicorn_tree',
      name: 'Unicorn Tree',
      tagline: 'Iridescent pastel prism canopy of imagination.',
      costCoins: 960,
      canopyPrimary: Color(0xFFE879F9),
      canopySecondary: Color(0xFF67E8F9),
      trunkColor: Color(0xFFF1F5F9),
      shape: 'worldtree',
      category: 'fantasy',
    ),
    TreeSpecies(
      id: 'worldtree',
      name: 'Golden Worldtree',
      tagline: 'Mythic canopy unlocked by dedicated masters.',
      costCoins: 1500,
      canopyPrimary: Color(0xFFF59E0B),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF92400E),
      shape: 'worldtree',
      category: 'fantasy',
    ),

    // ==================== 5. SEASONAL, COZY & TREATS (11) ====================
    TreeSpecies(
      id: 'treehouse',
      name: 'Cozy Treehouse',
      tagline: 'Warm wooden study cabin nestled in the branches.',
      costCoins: 350,
      canopyPrimary: Color(0xFF16A34A),
      canopySecondary: Color(0xFFD97706),
      trunkColor: Color(0xFF78350F),
      shape: 'treehouse',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'nest',
      name: "Bird's Nest",
      tagline: 'Peaceful twig nest with robin-blue eggs.',
      costCoins: 280,
      canopyPrimary: Color(0xFF22C55E),
      canopySecondary: Color(0xFF38BDF8),
      trunkColor: Color(0xFF78350F),
      shape: 'fruit',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'snowdrop',
      name: 'Snowdrop',
      tagline: 'Delicate white bells heralding early spring.',
      costCoins: 340,
      canopyPrimary: Color(0xFFE0F2FE),
      canopySecondary: Color(0xFFFFFFFF),
      trunkColor: Color(0xFF15803D),
      shape: 'wisteria',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'snowflake_bush',
      name: 'Snowflake Bush',
      tagline: 'Sparkling frosted glacier crystal shrub.',
      costCoins: 420,
      canopyPrimary: Color(0xFF38BDF8),
      canopySecondary: Color(0xFFE0F2FE),
      trunkColor: Color(0xFF64748B),
      shape: 'celestial',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'winter_starlight',
      name: 'Winter Starlight',
      tagline: 'Festive snow-dusted evergreen crowned with a star.',
      costCoins: 500,
      canopyPrimary: Color(0xFF0F766E),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF5C3A21),
      shape: 'cedar',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'pumpkin',
      name: 'Autumn Pumpkin',
      tagline: 'Cozy harvest pumpkin patch for October sprints.',
      costCoins: 240,
      canopyPrimary: Color(0xFFF97316),
      canopySecondary: Color(0xFF22C55E),
      trunkColor: Color(0xFF15803D),
      shape: 'mushroom',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'spooky_tree',
      name: 'Spooky Tree',
      tagline: 'Gnarled Halloween silhouette with glowing fireflies.',
      costCoins: 480,
      canopyPrimary: Color(0xFF6D28D9),
      canopySecondary: Color(0xFFFACC15),
      trunkColor: Color(0xFF1E1B4B),
      shape: 'spooky',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'money_fortune',
      name: 'Money Fortune Tree',
      tagline: 'Golden prosperity coins & lucky crimson ribbons.',
      costCoins: 620,
      canopyPrimary: Color(0xFFF59E0B),
      canopySecondary: Color(0xFFEF4444),
      trunkColor: Color(0xFF78350F),
      shape: 'fruit',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'choco_cake',
      name: 'Strawberry Choco Cake',
      tagline: 'Anniversary celebration cake for milestone weeks!',
      costCoins: 360,
      canopyPrimary: Color(0xFF78350F),
      canopySecondary: Color(0xFFF43F5E),
      trunkColor: Color(0xFFFDE68A),
      shape: 'cake',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'matcha_cake',
      name: 'Matcha Azuki Cake',
      tagline: 'Kyoto green-tea layered patisserie treat.',
      costCoins: 360,
      canopyPrimary: Color(0xFF22C55E),
      canopySecondary: Color(0xFFFEF08A),
      trunkColor: Color(0xFF78350F),
      shape: 'cake',
      category: 'seasonal',
    ),
    TreeSpecies(
      id: 'tiramisu',
      name: 'Tiramisu Tower',
      tagline: 'Espresso-dusted dessert reward for deep work.',
      costCoins: 360,
      canopyPrimary: Color(0xFFD97706),
      canopySecondary: Color(0xFFFEF3C7),
      trunkColor: Color(0xFF451A03),
      shape: 'cake',
      category: 'seasonal',
    ),
  ];

  int coins = 150; // Starter bonus so users can immediately unlock a skin!
  Set<String> unlockedIds = {'oak', 'pine'};
  String activeSpeciesId = 'oak';
  Set<String> unlockedBiomeIds = {'mossy'};
  String activeBiomeId = 'mossy';
  List<PlantedTree> plantedTrees = [];
  bool _loaded = false;

  TreeSpecies speciesById(String id) {
    for (final s in catalog) {
      if (s.id == id) return s;
    }
    return catalog.first;
  }

  TreeSpecies get activeSpecies => speciesById(activeSpeciesId);

  bool isUnlocked(String id) => unlockedIds.contains(id);

  ForestBiome biomeById(String id) {
    for (final b in biomes) {
      if (b.id == id) return b;
    }
    return biomes.first;
  }

  ForestBiome get activeBiome => biomeById(activeBiomeId);

  bool isBiomeUnlocked(String id) => unlockedBiomeIds.contains(id);

  Future<bool> unlockBiome(String id) async {
    if (unlockedBiomeIds.contains(id)) {
      activeBiomeId = id;
      notifyListeners();
      await _persist();
      return true;
    }
    final b = biomeById(id);
    if (coins < b.costCoins) return false;
    coins -= b.costCoins;
    unlockedBiomeIds = {...unlockedBiomeIds, id};
    activeBiomeId = id;
    notifyListeners();
    await _persist();
    return true;
  }

  Future<void> selectBiome(String id) async {
    if (!unlockedBiomeIds.contains(id)) return;
    activeBiomeId = id;
    notifyListeners();
    await _persist();
  }

  int get healthyTreesCount => plantedTrees.where((t) => !t.withered).length;
  int get witheredTreesCount => plantedTrees.where((t) => t.withered).length;

  /// Combines explicitly planted trees with any FocusLog entries that don't yet have a matching tree,
  /// so users immediately see a lush forest reflecting their full focus history!
  List<PlantedTree> combinedForest(List<FocusLog> focusLogs) {
    final result = [...plantedTrees];
    final existingTitlesDates = plantedTrees
        .map((t) => '${t.title.toLowerCase()}|${formatYmd(t.plantedAt)}|${t.minutes}')
        .toSet();
    for (final l in focusLogs) {
      if (l.deleted) continue;
      final key = '${l.title.toLowerCase()}|${formatYmd(l.loggedDate)}|${l.minutes}';
      if (existingTitlesDates.contains(key)) continue;
      final pool = _speciesForCategory(l.category);
      result.add(
        PlantedTree(
          id: 'log-${l.id}',
          speciesId: pool,
          title: l.title,
          category: l.category,
          minutes: l.minutes,
          plantedAt: l.loggedDate,
          withered: false,
          coinsEarned: coinsForMinutes(l.minutes),
        ),
      );
    }
    result.sort((a, b) => b.plantedAt.compareTo(a.plantedAt));
    return result;
  }

  static String _speciesForCategory(String category) {
    final c = category.trim().toLowerCase();
    if (c == 'study') return 'pine';
    if (c == 'focus' || c == 'deep_work') return 'oak';
    if (c == 'personal') return 'birch';
    return 'oak';
  }

  static const List<String> _shortMonths = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static const List<String> _fullMonths = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  /// Half-open local calendar bounds [start, end) for the selected Forest period.
  static ({DateTime start, DateTime end}) periodBounds(ForestPeriod period, DateTime anchor) {
    final dayStart = DateTime(anchor.year, anchor.month, anchor.day);
    switch (period) {
      case ForestPeriod.day:
        return (start: dayStart, end: DateTime(dayStart.year, dayStart.month, dayStart.day + 1));
      case ForestPeriod.week:
        final monday = DateTime(dayStart.year, dayStart.month, dayStart.day - (dayStart.weekday - 1));
        return (start: monday, end: DateTime(monday.year, monday.month, monday.day + 7));
      case ForestPeriod.month:
        return (start: DateTime(anchor.year, anchor.month, 1), end: DateTime(anchor.year, anchor.month + 1, 1));
      case ForestPeriod.year:
        return (start: DateTime(anchor.year, 1, 1), end: DateTime(anchor.year + 1, 1, 1));
      case ForestPeriod.all:
        return (start: DateTime(1970, 1, 1), end: DateTime(2100, 1, 1));
    }
  }

  /// Steps the calendar anchor backward (delta = -1) or forward (delta = +1) by one period.
  static DateTime stepAnchor(ForestPeriod period, DateTime anchor, int delta) {
    switch (period) {
      case ForestPeriod.day:
        return DateTime(anchor.year, anchor.month, anchor.day + delta);
      case ForestPeriod.week:
        return DateTime(anchor.year, anchor.month, anchor.day + delta * 7);
      case ForestPeriod.month:
        return DateTime(anchor.year, anchor.month + delta, 1);
      case ForestPeriod.year:
        return DateTime(anchor.year + delta, 1, 1);
      case ForestPeriod.all:
        return anchor;
    }
  }

  /// Returns true if [anchor] falls inside the same calendar period as [now].
  static bool isCurrentPeriod(ForestPeriod period, DateTime anchor, {DateTime? nowOverride}) {
    if (period == ForestPeriod.all) return true;
    final now = nowOverride ?? DateTime.now();
    final b = periodBounds(period, anchor);
    return !now.isBefore(b.start) && now.isBefore(b.end);
  }

  /// Human-readable label for the Forest Garden date stepper bar.
  static String periodLabel(ForestPeriod period, DateTime anchor, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final b = periodBounds(period, anchor);
    switch (period) {
      case ForestPeriod.day:
        final d = b.start;
        final m = _shortMonths[d.month - 1];
        if (d == today) return 'Today · $m ${d.day}';
        if (d == DateTime(today.year, today.month, today.day - 1)) return 'Yesterday · $m ${d.day}';
        return '$m ${d.day}, ${d.year}';
      case ForestPeriod.week:
        final s = b.start;
        final e = DateTime(b.end.year, b.end.month, b.end.day - 1);
        final sm = _shortMonths[s.month - 1];
        final em = _shortMonths[e.month - 1];
        if (s.year != e.year) {
          return '$sm ${s.day}, ${s.year} – $em ${e.day}, ${e.year}';
        }
        if (s.month == e.month) {
          return '$sm ${s.day} – ${e.day}, ${e.year}';
        }
        return '$sm ${s.day} – $em ${e.day}, ${e.year}';
      case ForestPeriod.month:
        return '${_fullMonths[anchor.month - 1]} ${anchor.year}';
      case ForestPeriod.year:
        return '${anchor.year}';
      case ForestPeriod.all:
        return 'All Time';
    }
  }

  /// Filters planted trees by calendar period [start, end) and optional healthy/withered status.
  static List<PlantedTree> filterTrees(
    List<PlantedTree> trees, {
    required ForestPeriod period,
    required DateTime anchor,
    ForestHealthFilter health = ForestHealthFilter.all,
  }) {
    final bounds = periodBounds(period, anchor);
    return trees.where((t) {
      if (period != ForestPeriod.all) {
        if (t.plantedAt.isBefore(bounds.start) || !t.plantedAt.isBefore(bounds.end)) {
          return false;
        }
      }
      if (health == ForestHealthFilter.healthy && t.withered) return false;
      if (health == ForestHealthFilter.withered && !t.withered) return false;
      return true;
    }).toList();
  }

  static int coinsForMinutes(int minutes) {
    if (minutes <= 0) return 0;
    final bonus = minutes >= 60 ? 25 : (minutes >= 45 ? 12 : (minutes >= 25 ? 5 : 0));
    return (minutes * 1.2).round() + bonus;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      coins = (prefs.getInt(_coinsKey) ?? 150).clamp(0, 999999);
      final rawUnlocked = prefs.getStringList(_unlockedKey);
      if (rawUnlocked != null && rawUnlocked.isNotEmpty) {
        unlockedIds = {'oak', 'pine', ...rawUnlocked};
      }
      final savedActive = prefs.getString(_activeKey);
      if (savedActive != null && unlockedIds.contains(savedActive)) {
        activeSpeciesId = savedActive;
      }
      final rawBiomes = prefs.getStringList(_unlockedBiomesKey);
      if (rawBiomes != null && rawBiomes.isNotEmpty) {
        unlockedBiomeIds = {'mossy', ...rawBiomes};
      }
      final savedBiome = prefs.getString(_activeBiomeKey);
      if (savedBiome != null && unlockedBiomeIds.contains(savedBiome)) {
        activeBiomeId = savedBiome;
      }
      final rawTrees = prefs.getString(_treesKey);
      if (rawTrees != null) {
        final decoded = jsonDecode(rawTrees) as List;
        plantedTrees = decoded
            .whereType<Map>()
            .map((m) => PlantedTree.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_coinsKey, coins);
      await prefs.setStringList(_unlockedKey, unlockedIds.toList());
      await prefs.setString(_activeKey, activeSpeciesId);
      await prefs.setStringList(_unlockedBiomesKey, unlockedBiomeIds.toList());
      await prefs.setString(_activeBiomeKey, activeBiomeId);
      await prefs.setString(_treesKey, jsonEncode(plantedTrees.map((t) => t.toJson()).toList()));
    } catch (_) {}
  }

  Future<bool> unlockSpecies(String id) async {
    if (unlockedIds.contains(id)) {
      activeSpeciesId = id;
      notifyListeners();
      await _persist();
      return true;
    }
    final sp = speciesById(id);
    if (coins < sp.costCoins) return false;
    coins -= sp.costCoins;
    unlockedIds = {...unlockedIds, id};
    activeSpeciesId = id;
    notifyListeners();
    await _persist();
    return true;
  }

  Future<void> selectSpecies(String id) async {
    if (!unlockedIds.contains(id)) return;
    activeSpeciesId = id;
    notifyListeners();
    await _persist();
  }

  Future<PlantedTree> plantTree({
    required String title,
    required int minutes,
    String category = 'focus',
    DateTime? plantedAt,
    bool withered = false,
  }) async {
    final earned = withered ? 0 : coinsForMinutes(minutes);
    final tree = PlantedTree(
      id: _uuid.v4(),
      speciesId: activeSpeciesId,
      title: title.trim().isEmpty ? 'Deep Focus' : title.trim(),
      category: category,
      minutes: minutes.clamp(1, 1440),
      plantedAt: plantedAt ?? DateTime.now(),
      withered: withered,
      coinsEarned: earned,
    );
    if (!withered) coins += earned;
    plantedTrees = [tree, ...plantedTrees];
    if (plantedTrees.length > 500) plantedTrees = plantedTrees.sublist(0, 500);
    notifyListeners();
    await _persist();
    return tree;
  }
}
