import 'package:heart_models/heart_models.dart';
import 'package:http/http.dart' as http;
import 'package:mockito/annotations.dart';

/// The mocks the route tests share; `support/http.dart` hands them out.
@GenerateNiceMocks(
  [
    // the verbs a test stubs; `support/http.dart`'s MockClient sends through them
    MockSpec<http.Client>(as: #MockHttpVerbs),
    MockSpec<Exercise>(),
  ],
)
void main() {
  //
}
