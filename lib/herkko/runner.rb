require "herkko/github_ci"
require "open3"

module Herkko
  class Runner
    # herkko's own commands; anything else is passed to the heroku CLI.
    COMMANDS = ["changelog", "console", "deploy", "migrate", "seed"].freeze

    attr_reader :environment, :command, :arguments

    def initialize(argv, shell: Herkko::Shell.new)
      @shell = shell
      argv.dup.tap do |arguments|
        @environment = arguments.shift
        @command = arguments.shift
        @arguments = arguments unless arguments.empty?
      end
    end

    def call
      if ["version", "--version"].include?(environment)
        return print_version
      end

      if ["help", "--help", "usage"].include?(environment)
        return print_usage
      end

      if environment.nil? || command.nil?
        print_usage
        return false
      end

      if COMMANDS.include?(command)
        public_send(command)
      else
        shell.stream("heroku", command, arguments, "-r#{environment}")
      end
    end

    def print_version
      Herkko.puts "Herkko #{Herkko::VERSION}"
      true
    end

    def print_usage
      usage_contents = File.read(
        File.join(File.dirname(__FILE__), "..", "..", "usage.txt")
      )
      Herkko.puts usage_contents
      true
    end

    def changelog
      return false unless fetch_currently_deployed_version

      puts git_changelog
      true
    end

    def deploy
      Herkko.info "Doing #{forced? ? "forced(!) " : ""}deployment to #{environment}..."
      unless fetch_currently_deployed_version
        Herkko.info "Could not fetch #{environment}. Is there a git remote called #{environment}?"
        return false
      end

      if currently_deployed_to(environment).nil?
        Herkko.info "Nothing found at #{environment}/master. Assuming migrations are needed."
      end

      Herkko.info "Pushing commit #{to_be_deployed_sha} from branch #{current_branch} to Heroku..."
      puts

      Herkko.info("Deploying changes:")

      puts
      puts git_changelog
      puts

      ci_state = if skip_ci_check?
        :skip
      else
        check_ci
      end

      if ci_state == :green
        Herkko.info "CI is green. Deploying..."

        deploy!
      elsif ci_state == :skip
        Herkko.info "Skipping CI. Deploying..."

        deploy!
      elsif ci_state == :not_used
        Herkko.info "CI not in use for this project. Deploying..."

        deploy!
      elsif ci_state == :yellow
        Herkko.info "CI is running. Wait a while."
        false
      elsif ci_state == :queued
        Herkko.info "Build is queued in CI. Wait a while."
        false
      elsif ci_state == :red
        Herkko.info "CI is red. Not deploying."
        false
      elsif ci_state == :not_pushed
        Herkko.info "Commit #{to_be_deployed_sha} is not on GitHub, so CI has not tested it. Push it first, then deploy."
        false
      else
        Herkko.info "CI is in unknown state (#{ci_state}). Can't continue."
        false
      end
    end

    def console
      shell.stream("heroku", "run", "rails", "console", "-r", environment)
    end

    def seed
      shell.stream("heroku", "run", "rake", "db:seed", "-r", environment)
    end

    def migrate
      Herkko.info "Migrating database..."
      shell.stream("heroku", "run", "rake", "db:migrate", "-r", environment) &&
        shell.stream("heroku", "restart", "-r", environment)
    end

    def forced?
      arguments && arguments.include?("--force")
    end

    def push_new_code
      pushed = shell.stream(
        "git",
        "push",
        environment,
        "#{to_be_deployed_sha}:refs/heads/master",
        forced? ? "--force" : nil
      )
      puts
      Herkko.info "Pushing to #{environment} failed. Not migrating." unless pushed
      pushed
    end

    def enable_maintenance_mode
      shell.stream "heroku", "maintenance:on", "-r", environment
    end

    def disable_maintenance_mode
      shell.stream "heroku", "maintenance:off", "-r", environment
    end

    private

    attr_reader :shell

    def check_ci
      Herkko.info "Checking CI..."

      ci_client.status_for(to_be_deployed_sha)
    end

    def deploy!
      run_migrations = migrations_needed?
      # Checked before pushing: the push moves <environment>/master to HEAD,
      # after which the diff is always empty.
      seed_changed = seed_file_changed?

      succeeded = in_maintenance_mode do
        push_new_code && migrate_if_needed(run_migrations)
      end

      if succeeded && seed_changed
        Herkko.info "NOTE: Seed file seem the have changed. Make sure to run it if needed."
      end

      print_after_deployment_instructions if succeeded
      succeeded
    end

    def migrate_if_needed(run_migrations)
      if !run_migrations
        Herkko.info "No need to migrate."
        true
      elsif procfile_release_defined?
        Herkko.info "This release has new migrations but because project has Release Phase defined in Procfile, the migrations are not automatically run."
        true
      else
        migrate
      end
    end

    def in_maintenance_mode
      return yield unless use_maintenace_mode?

      unless enable_maintenance_mode
        Herkko.info "Could not turn on maintenance mode. Not deploying."
        return false
      end

      succeeded = false
      begin
        succeeded = yield && disable_maintenance_mode
      ensure
        print_maintenance_mode_still_on unless succeeded
      end
      succeeded
    end

    def print_maintenance_mode_still_on
      Herkko.info "Maintenance mode is still ON for #{environment} because the deployment did not finish."
      Herkko.info "When the app is ready, turn it off with: heroku maintenance:off -r #{environment}"
    end

    def skip_ci_check?
      arguments && arguments.include?("--skip-ci-check")
    end

    def use_maintenace_mode?
      arguments && arguments.include?("--maintenance-mode")
    end

    def migrations_needed?
      file_changed?("db/migrate")
    end

    def seed_file_changed?
      file_changed?("db/seeds.rb")
    end

    def procfile_release_defined?
      return false unless File.exist?("Procfile")

      procfile_contents = File.read("Procfile")
      !!procfile_contents.match(/^release:/)
    end

    def current_branch
      shell.capture("git", "rev-parse", "--abbrev-ref", "HEAD")[0].strip
    end

    # nil when the remote has no master branch: a first deploy, or an app
    # that was last pushed to main.
    def currently_deployed_to(environment)
      stdout, _stderr, status = shell.capture(
        "git", "rev-parse", "--verify", "--quiet", "#{environment}/master^{commit}"
      )
      stdout.strip if status.success?
    end

    def to_be_deployed_sha
      shell.capture("git", "rev-parse", "HEAD")[0].strip
    end

    # When herkko can't tell what is deployed it assumes the file changed:
    # running db:migrate needlessly is harmless, skipping a needed one is not.
    def file_changed?(file_path)
      deployed_sha = currently_deployed_to(environment)
      return true if deployed_sha.nil?

      files, _stderr, status = shell.capture(
        "git",
        "diff",
        "--name-only",
        deployed_sha,
        to_be_deployed_sha
      )
      return true unless status.success?

      files.split("\n").any? {|filename| filename.match(Regexp.new(file_path)) }
    end

    def fetch_currently_deployed_version
      shell.stream("git", "fetch", environment)
    end

    def git_changelog
      deployed_sha = currently_deployed_to(environment)
      if deployed_sha.nil?
        return "(Nothing found at #{environment}/master, so there is no changelog.)"
      end

      shell.capture(
        "git",
        "log",
        "--pretty=format:%C(yellow)%h %Cblue%ad%Creset %an %Cgreen%s%Creset",
        "--date=short",
        "#{deployed_sha}..#{to_be_deployed_sha}"
      )[0]
    end

    def print_after_deployment_instructions
      after_deployment_instructions = Dir.glob(
        File.join(Dir.pwd, "after_deployment.*")
      )
      if after_deployment_instructions.any?
        Herkko.info "After deployment instructions:"
        after_deployment_instructions.each do |file_name|
          puts
          puts File.read(file_name)
          puts
        end
      end
    end

    def ci_client
      @ci_client ||= Herkko::GithubCi.new(shell)
    end
  end
end
