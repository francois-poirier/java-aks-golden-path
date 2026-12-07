package demo;

import com.azure.messaging.eventhubs.EventProcessorClient;
import com.azure.messaging.eventhubs.EventProcessorClientBuilder;
import com.azure.messaging.eventhubs.checkpointstore.blob.BlobCheckpointStore;
import com.azure.storage.blob.BlobContainerClientBuilder;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.annotation.Bean;

/**
 * Sample Event Hubs consumer for the golden path. Like orders-service, it has no
 * telemetry code: the OTel agent continues the producer's trace for each event.
 */
@SpringBootApplication
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);

  /** Checkpoints go to Blob, so a restarted or scaled-out pod resumes where it left off. */
  @Bean(initMethod = "start", destroyMethod = "stop")
  EventProcessorClient processor(
      @Value("${spring.cloud.azure.eventhubs.connection-string}") String connectionString,
      @Value("${spring.cloud.azure.eventhubs.event-hub-name}") String hub,
      @Value("${spring.cloud.azure.eventhubs.consumer.consumer-group}") String consumerGroup,
      @Value("${spring.cloud.azure.eventhubs.processor.checkpoint-store.connection-string}") String storage,
      @Value("${spring.cloud.azure.eventhubs.processor.checkpoint-store.container-name}") String container) {
    var checkpoints = new BlobContainerClientBuilder()
        .connectionString(storage).containerName(container).buildAsyncClient();
    return new EventProcessorClientBuilder()
        .connectionString(connectionString, hub)
        .consumerGroup(consumerGroup)
        .checkpointStore(new BlobCheckpointStore(checkpoints))
        .processEvent(ctx -> {
          log.info("order shipped: {}", ctx.getEventData().getBodyAsString());
          ctx.updateCheckpoint();
        })
        .processError(ctx -> log.warn("partition {}: {}",
            ctx.getPartitionContext().getPartitionId(), ctx.getThrowable().toString()))
        .buildEventProcessorClient();
  }

  public static void main(String[] args) {
    SpringApplication.run(App.class, args);
  }
}
