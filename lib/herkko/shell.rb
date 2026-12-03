module Herkko
  # Every external command Runner runs (git, heroku and later gh) goes
  # through a Shell, so specs can hand Runner a stand-in that records the
  # commands instead of reaching Heroku or GitHub.
  class Shell
    # Returns [stdout, stderr, Process::Status].
    def capture(*command)
      Herkko.run(*command)
    end

    # Streams the command's output to the terminal. Returns true, false or
    # nil, like Kernel#system.
    def stream(*command)
      Herkko.run_with_output(*command)
    end
  end
end
