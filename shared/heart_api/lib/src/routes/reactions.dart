part of '../api.dart';

/// Reactions on what people can read (heart-of-yours#580): one word per
/// person per thing, in the clear beside it. A reaction to a coaching message
/// is no part of this: it is an item of its thread, sealed like the message.
///
/// A refusal is a [ServerRefusal], as everywhere: `403` for a stranger, `404`
/// for a thing the caller can't see.
mixin _ReactionRoutes on Requests {
  /// Who reacted to the thing, newest first, with how many of each word and
  /// the caller's own.
  Future<Reactions> getReactions(ReactionTarget targetType, String targetId, {int? limit}) async {
    final (json, _) = await get(
      Router.reactions(targetType.value, targetId),
      query: switch (limit) {
        final int limit => {'limit': '$limit'},
        null => null,
      },
    );
    return Reactions.fromJson(json);
  }

  /// Leaves [kind] as the caller's one reaction to the thing, over a word
  /// they left before. [at] is when they did, by this device.
  Future<Reaction> setReaction(
    ReactionTarget targetType,
    String targetId, {
    required String kind,
    DateTime? at,
  }) async {
    final (json, _) = await put(
      Router.reactions(targetType.value, targetId),
      body: {'kind': kind, 'at': ?at?.toUtc().toIso8601String()},
    );
    return Reaction.fromJson(json);
  }

  /// Takes the caller's reaction off the thing. Nothing there is no error.
  Future<void> removeReaction(ReactionTarget targetType, String targetId) {
    return delete(Router.reactions(targetType.value, targetId));
  }
}
