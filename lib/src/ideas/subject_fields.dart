import 'topic_history.dart';

/// The fields a batch can be spread across, so ten videos are about ten
/// different corners of the world rather than ten corners of one shop.
///
/// A batch written on a single subject repeats itself no matter how the ideas
/// are worded. Ten videos about retail fixtures came out as three about
/// trolleys, two about freezer doors and two about scanners — not because
/// anything was reworded, but because six objects cannot carry ten videos.
/// Handing each video its own field removes the arithmetic that causes it.
///
/// Every entry has to pass the same test the subjects always did: a stock
/// library must be able to show it. That rules out fields made of events and
/// ideas, and it is why the past appears here as the things it left behind —
/// a castle wall, a museum case — rather than as history.
class SubjectFields {
  const SubjectFields._();

  /// Wide, filmable fields, each far enough from the others that two videos
  /// drawn from different entries cannot be about the same object.
  static const pool = <String>[
    'cars and driving',
    'animals in the wild',
    'birds',
    'insects',
    'dogs and cats',
    'food and cooking',
    'bread, coffee and everyday staples',
    'farming and where food comes from',
    'plants, trees and gardens',
    'the sea, boats and fishing',
    'rivers, lakes and rain',
    'mountains, caves and deserts',
    'weather and the sky',
    'space and rockets',
    'the human body',
    'sleep and daily rhythms',
    'medicine and hospitals',
    'sport and how bodies move',
    'clothes, shoes and textiles',
    'houses and how they are built',
    'bridges, tunnels and roads',
    'trains and railways',
    'aircraft and airports',
    'ships, ports and cargo',
    'hand tools and the trades',
    'metal, welding and workshops',
    'glass, ceramics and stone',
    'paper, printing and books',
    'locks, keys and safes',
    'clocks and how time is kept',
    'maps, signs and finding the way',
    'music and instruments',
    'photography and film',
    'money, coins and banks',
    'post, parcels and delivery',
    'rubbish, recycling and what is thrown away',
    'water, pipes and drains',
    'electricity in the home',
    'fire and how it is fought',
    'old buildings and what the past left behind',
    'museums and objects that outlived their owners',
    'words and where they came from',
  ];

  /// Picks [count] fields, the longest-unused first.
  ///
  /// Deterministic on purpose. A random draw would sometimes hand two
  /// consecutive batches the same field and there would be no way to tell it
  /// from a bug; walking the pool in order of last use means every field gets
  /// its turn before any field gets a second one.
  static List<String> pick({
    required int count,
    required TopicHistory history,
  }) {
    // How many runs ago each field was last used. A field never used scores
    // above every field that has been, so fresh ground is always taken first.
    final lastUsed = <String, int>{};
    for (var run = 0; run < history.topics.length; run++) {
      for (final field in parse(history.topics[run])) {
        lastUsed[field] = run;
      }
    }

    final ordered = [...pool]..sort((a, b) {
        final byAge = (lastUsed[a] ?? -1).compareTo(lastUsed[b] ?? -1);
        if (byAge != 0) return byAge;
        // Pool order breaks the tie, so the choice is reproducible.
        return pool.indexOf(a).compareTo(pool.indexOf(b));
      });

    return ordered.take(count.clamp(0, pool.length)).toList();
  }

  /// The fields inside a topic line written by [label].
  ///
  /// The topic of a spread batch is the list of its fields, which makes the
  /// batch self-describing: the banner, the archive folder and the saved
  /// scripts all say what the run covered, and a resumed run recovers the
  /// fields without another file to keep in step.
  static List<String> parse(String topic) =>
      pool.where(topic.contains).toList();

  /// The topic line for a batch spread across [fields].
  ///
  /// Separated by a bar rather than a comma because several fields carry
  /// commas of their own, and a line a person cannot read back is not a
  /// description of anything.
  static String label(List<String> fields) => fields.join(' | ');
}
