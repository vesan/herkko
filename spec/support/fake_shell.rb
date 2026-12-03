# Stands in for Herkko::Shell in specs. git commands run for real (against
# the throwaway project from GitProject); every other command (heroku, gh)
# is only recorded and answered from canned results, so specs never reach
# Heroku or GitHub. All commands, git included, are recorded in `commands`.
class FakeShell
  Status = Struct.new(:exitstatus) do
    def success?
      exitstatus == 0
    end
  end

  attr_reader :commands

  def initialize
    @real_shell = Herkko::Shell.new
    @commands = []
    @capture_results = {}
    @stream_results = {}
  end

  def on_capture(*command, stdout: "", stderr: "", exitstatus: 0, raises: nil)
    @capture_results[command] = { result: [stdout, stderr, Status.new(exitstatus)], raises: raises }
  end

  def on_stream(*command, returns: true, raises: nil)
    @stream_results[command] = { result: returns, raises: raises }
  end

  def capture(*command)
    command = command.flatten.compact
    @commands << command
    return @real_shell.capture(*command) if command.first == "git"

    answer(@capture_results.fetch(command, { result: ["", "", Status.new(0)] }))
  end

  def stream(*command)
    command = command.flatten.compact
    @commands << command
    return @real_shell.stream(*command) if command.first == "git"

    answer(@stream_results.fetch(command, { result: true }))
  end

  def non_git_commands
    commands.reject { |command| command.first == "git" }
  end

  private

  def answer(canned)
    raise canned[:raises] if canned[:raises]

    canned[:result]
  end
end
