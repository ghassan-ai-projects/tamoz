# frozen_string_literal: true

module EpisodeWorkerFixture
  private

  def worker
    Tamoz::Stream::EpisodeWorker.new(
      worker_version: '1.0.0.rc.1',
      lane_config: Tamoz::Agent::LaneConfig.build(
        'fast' => 'flash', 'deep' => 'pro', 'batch' => 'flash'
      )
    )
  end
end
