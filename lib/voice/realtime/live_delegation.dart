/// A foreground request for the application's read-only business context.
/// Never treat the model's free-form summary as a training state command.
class LiveDelegation {
  const LiveDelegation(this.id, this.summary, this.supplements);
  final String id, summary;
  final List<String> supplements;
}

typedef LiveTaskHandler = Future<String> Function(LiveDelegation task);
