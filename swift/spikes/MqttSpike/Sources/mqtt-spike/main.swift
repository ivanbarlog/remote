import Foundation
import MqttSpike

// Usage: REMOTE_IOT_SPIKE_TOKEN=... swift run mqtt-spike
guard let cfg = SpikeConfig.fromEnvironment() else {
    print("REMOTE_IOT_SPIKE_TOKEN not set")
    exit(2)
}
exit(await runAllSpikeSteps(cfg) ? 0 : 1)
