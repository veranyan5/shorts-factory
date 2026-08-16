import 'package:shorts_factory/shorts_factory.dart';

/// Prints where a batch of a given size would land, for eyeballing the
/// schedule without uploading anything.
///
/// Usage: dart run tool/schedule_preview.dart [count]
void main(List<String> args) {
  final count = args.isEmpty ? 10 : int.tryParse(args.first) ?? 10;

  final config = AppConfig.load('config/config.yaml');
  final schedule = PublishSchedule.parse(config.schedule.slots);
  final times = schedule.nextSlots(count, from: DateTime.now());

  String two(int n) => n.toString().padLeft(2, '0');

  print('${config.schedule.slots.length} slots configured, '
      '$count videos to place\n');

  for (var i = 0; i < times.length; i++) {
    final at = times[i];
    final east = at.subtract(const Duration(hours: 8));
    print('  ${i + 1
    }.  ${two(at.day)}.${two(at.month)} ${two(at.hour)}:${two(at.minute)}'
        '   ${two(east.hour)}:${two(east.minute)} US East');
  }
}
