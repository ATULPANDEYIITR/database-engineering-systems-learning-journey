import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Infrastructure Capacity Planning Calculator.
 * Requires Java 17.
 */
public class CapacityPlanner {

    private static final double[] DEFAULTS = {
        16, 64, 10, 12000, 0.25, 3, 0.70, 0.20
    };

    record CapacityInput(
        double cpu,
        double memory,
        double storage,
        double iops,
        double growth,
        int years,
        double utilization,
        double headroom
    ) {}

    record CapacityResult(
        double current,
        double projected,
        long required
    ) {}

    private static void validate(CapacityInput input) {

        double[] values = {
            input.cpu(),
            input.memory(),
            input.storage(),
            input.iops(),
            input.growth(),
            input.utilization(),
            input.headroom()
        };

        for (double value : values) {
            if (!Double.isFinite(value)) {
                throw new IllegalArgumentException(
                    "All input values must be finite."
                );
            }
        }

        if (input.cpu() <= 0 ||
            input.memory() <= 0 ||
            input.storage() <= 0 ||
            input.iops() <= 0) {

            throw new IllegalArgumentException(
                "Current capacity values must be positive."
            );
        }

        if (input.growth() < 0 || input.growth() > 5) {
            throw new IllegalArgumentException(
                "Growth must be between 0 and 5."
            );
        }

        if (input.years() < 0 || input.years() > 30) {
            throw new IllegalArgumentException(
                "Years must be between 0 and 30."
            );
        }

        if (input.utilization() <= 0 ||
            input.utilization() > 1) {

            throw new IllegalArgumentException(
                "Utilization must be greater than 0 and at most 1."
            );
        }

        if (input.headroom() < 0 || input.headroom() > 2) {
            throw new IllegalArgumentException(
                "Headroom must be between 0 and 2."
            );
        }
    }

    private static long roundUp(double value, String metric) {
        if (!Double.isFinite(value) ||
            value > Long.MAX_VALUE) {
            throw new ArithmeticException(
                "Capacity overflow for " + metric
            );
        }

        return (long) Math.ceil(value);
    }

    public static Map<String, CapacityResult> calculate(
        CapacityInput input
    ) {
        validate(input);

        double growthFactor = Math.pow(
            1.0 + input.growth(),
            input.years()
        );

        double provisioningFactor =
            (1.0 + input.headroom()) / input.utilization();

        if (!Double.isFinite(growthFactor) ||
            !Double.isFinite(provisioningFactor)) {
            throw new ArithmeticException("Calculation overflow.");
        }

        Map<String, Double> metrics = new LinkedHashMap<>();

        metrics.put("CPU (vCPU)", input.cpu());
        metrics.put("Memory (GB)", input.memory());
        metrics.put("Storage (TB)", input.storage());
        metrics.put("IOPS", input.iops());

        Map<String, CapacityResult> results = new LinkedHashMap<>();

        for (Map.Entry<String, Double> entry : metrics.entrySet()) {
            String name = entry.getKey();
            double current = entry.getValue();

            double projected = current * growthFactor;
            double required = projected * provisioningFactor;

            if (!Double.isFinite(projected)) {
                throw new ArithmeticException(
                    "Projection overflow for " + name
                );
            }

            results.put(
                name,
                new CapacityResult(
                    current,
                    projected,
                    roundUp(required, name)
                )
            );
        }

        return results;
    }

    private static CapacityInput parseArguments(String[] args) {

        if (args.length == 0) {
            return new CapacityInput(
                DEFAULTS[0],
                DEFAULTS[1],
                DEFAULTS[2],
                DEFAULTS[3],
                DEFAULTS[4],
                (int) DEFAULTS[5],
                DEFAULTS[6],
                DEFAULTS[7]
            );
        }

        if (args.length != 8) {
            throw new IllegalArgumentException(
                "Usage: java CapacityPlanner CPU MEMORY_GB STORAGE_TB "
                + "IOPS GROWTH YEARS UTILIZATION HEADROOM"
            );
        }

        double[] values = new double[8];

        for (int i = 0; i < args.length; i++) {
            values[i] = Double.parseDouble(args[i]);

            if (!Double.isFinite(values[i])) {
                throw new IllegalArgumentException(
                    "All inputs must be finite."
                );
            }
        }

        if (values[5] != Math.floor(values[5]) ||
            values[5] < 0 || values[5] > 30) {
            throw new IllegalArgumentException(
                "Years must be an integer between 0 and 30."
            );
        }

        return new CapacityInput(
            values[0],
            values[1],
            values[2],
            values[3],
            values[4],
            (int) values[5],
            values[6],
            values[7]
        );
    }

    public static void main(String[] args) {

        try {
            CapacityInput input = parseArguments(args);

            Map<String, CapacityResult> results =
                calculate(input);

            System.out.println("\nINFRASTRUCTURE CAPACITY PLAN");
            System.out.println("============================");

            System.out.println(
                "Planning years: " + input.years()
            );

            System.out.printf(
                "Annual growth: %.2f%%%n",
                input.growth() * 100
            );

            System.out.printf(
                "Target utilization: %.2f%%%n",
                input.utilization() * 100
            );

            System.out.printf(
                "Headroom: %.2f%%%n",
                input.headroom() * 100
            );

            System.out.printf(
                "%-20s %15s %20s %20s%n",
                "RESOURCE",
                "CURRENT",
                "PROJECTED",
                "REQUIRED"
            );

            System.out.println("-".repeat(78));

            for (Map.Entry<String, CapacityResult> entry :
                results.entrySet()) {

                CapacityResult result = entry.getValue();

                System.out.printf(
                    "%-20s %15.2f %20.2f %20d%n",
                    entry.getKey(),
                    result.current(),
                    result.projected(),
                    result.required()
                );
            }

        } catch (IllegalArgumentException |
                 ArithmeticException error) {

            System.err.println("Error: " + error.getMessage());
            System.exit(1);
        }
    }
}
