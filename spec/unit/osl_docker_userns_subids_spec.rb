require 'tmpdir'
load File.expand_path('../../files/userns/osl-docker-userns-subids', __dir__)

describe OslDockerUsernsSubids do
  let(:names) { %w(dockremap 990) }
  let(:wanted) { "dockremap:1000000:10000\ndockremap:10000:1\ndockremap:1010001:55535\n" }

  def apply(content, check: false, id: 10_000)
    Dir.mktmpdir('userns-subids-spec') do |dir|
      path = File.join(dir, 'subuid')
      File.write(path, content) if content
      result = described_class.apply(path, names, 'dockremap', 1_000_000, id, check: check)
      [result, File.exist?(path) ? File.read(path) : nil, Dir.children(dir)]
    end
  end

  it 'maps the passed through id to itself and covers 65536 ids' do
    expect(described_class.ranges(1_000_000, 10_000)).to eq [[1_000_000, 10_000], [10_000, 1], [1_010_001, 55_535]]
    expect(described_class.ranges(1_000_000, 10_000).sum(&:last)).to eq 65_536
  end

  it 'rejects an id it cannot pass through' do
    expect { described_class.ranges(1_000_000, 0) }.to raise_error(ArgumentError, /must be between/)
    expect { described_class.ranges(1_000_000, 65_535) }.to raise_error(ArgumentError, /must be between/)
  end

  it 'appends its lines and keeps the others, without leaving a temp file' do
    result, content, files = apply("alfred:100000:65536\n")
    expect(result).to be false
    expect(content).to eq "alfred:100000:65536\n#{wanted}"
    expect(files).to eq ['subuid']
  end

  it 'puts back the order useradd changed' do
    _, content = apply("dockremap:10000:1\nalfred:100000:65536\ndockremap:1000000:10000\ndockremap:1010001:55535\n")
    expect(content).to eq "alfred:100000:65536\n#{wanted}"
  end

  it 'replaces ranges listed under the account uid' do
    _, content = apply("990:200000:65536\n")
    expect(content).to eq wanted
  end

  it 'leaves an ordered file alone, wherever the other lines are' do
    ordered = "#{wanted}strimzi:165536:65536"
    result, content = apply(ordered)
    expect(result).to be true
    expect(content).to eq ordered
  end

  it 'only reports with check' do
    result, content = apply("alfred:100000:65536\n", check: true)
    expect(result).to be false
    expect(content).to eq "alfred:100000:65536\n"
  end

  it 'creates a missing file' do
    expect(apply(nil)[1]).to eq wanted
  end

  it 'refuses a range another account holds' do
    expect { apply("other:1000500:100\n") }.to raise_error(RuntimeError, /overlaps/)
    expect { apply("other:1000:65536\n") }.to raise_error(RuntimeError, /overlaps/)
  end
end
