import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/body/body.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Which date a check-in sent today answers (#910).
void main() {
  CheckInRequest request(List<Map<String, dynamic>> due) {
    return CheckInRequest(
      schedule: CheckInSchedule.fromJson({
        'connectionId': 'c1',
        'every': 'week',
        'startsOn': '2027-01-04',
        'content': 'sealed',
        'updatedAt': '2027-01-01T00:00:00Z',
        'due': due,
      }),
      fields: const OpenedTo([KnownField(.bodyWeight)]),
      asCoach: false,
    );
  }

  test('the date due that nothing answers yet', () {
    final asked = request([
      {'dueOn': '2027-01-04'},
      {'dueOn': '2027-01-11'},
    ]);
    expect(checkInAnswers(asked, DateTime(2027, 1, 5)), DateTime(2027, 1, 4));
  });

  test('the next one, sent up to two days early', () {
    final asked = request([
      {'dueOn': '2027-01-04', 'checkInId': 'k1', 'sentAt': '2027-01-04T09:00:00Z'},
      {'dueOn': '2027-01-11'},
    ]);
    expect(checkInAnswers(asked, DateTime(2027, 1, 9)), DateTime(2027, 1, 11));
    expect(checkInAnswers(asked, DateTime(2027, 1, 6)), isNull, reason: 'five days early answers no date');
  });
}
