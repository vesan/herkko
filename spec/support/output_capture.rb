require "tempfile"

# Captures everything written to file descriptors 1 and 2, including output
# from child processes such as `git push`, so specs can assert on it and the
# spec run stays quiet.
module OutputCapture
  def capture_output
    stdout_file = Tempfile.new("herkko-stdout")
    stderr_file = Tempfile.new("herkko-stderr")
    original_stdout = $stdout.dup
    original_stderr = $stderr.dup
    $stdout.reopen(stdout_file)
    $stderr.reopen(stderr_file)
    yield
    $stdout.flush
    $stderr.flush
    [File.read(stdout_file.path), File.read(stderr_file.path)]
  ensure
    $stdout.reopen(original_stdout)
    $stderr.reopen(original_stderr)
    stdout_file.close!
    stderr_file.close!
  end
end
