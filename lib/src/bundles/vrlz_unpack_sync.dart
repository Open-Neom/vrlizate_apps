Future<T> run<T>(T Function() task) => Future.sync(task);
