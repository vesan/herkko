RSpec.describe Herkko::Shell do
  subject(:shell) { described_class.new }

  describe "#capture" do
    it "returns stdout, stderr and a status" do
      stdout, _stderr, status = shell.capture("git", "--version")

      expect(stdout).to start_with("git version")
      expect(status.success?).to be(true)
    end
  end

  describe "#stream" do
    it "returns true for a successful command" do
      expect(shell.stream("true")).to be(true)
    end

    it "returns false for a failing command" do
      expect(shell.stream("false")).to be(false)
    end
  end
end
