-- ============================================================
-- INFRASTRUCTURE CAPACITY PLANNING
-- PostgreSQL 14+
--
-- Calculates CPU, memory, storage and IOPS requirements.
-- Includes growth, utilization targets and operational headroom.
--
-- Growth and headroom are decimal fractions:
-- 0.25 = 25%
-- 0.20 = 20%
-- ============================================================

CREATE SCHEMA IF NOT EXISTS capacity_planning;

CREATE OR REPLACE FUNCTION capacity_planning.calculate_capacity(
    p_cpu NUMERIC,
    p_memory_gb NUMERIC,
    p_storage_tb NUMERIC,
    p_iops NUMERIC,
    p_annual_growth NUMERIC,
    p_years INTEGER,
    p_target_utilization NUMERIC,
    p_headroom NUMERIC
)
RETURNS TABLE (
    resource_name TEXT,
    current_capacity NUMERIC,
    projected_demand NUMERIC,
    required_capacity NUMERIC
)
LANGUAGE plpgsql
IMMUTABLE
STRICT
AS $$
DECLARE
    v_growth_factor NUMERIC;
    v_provisioning_factor NUMERIC;
    v_maximum NUMERIC := 1e100;
BEGIN

    -- --------------------------------------------------------
    -- Input validation
    -- --------------------------------------------------------

    IF p_cpu <= 0
       OR p_memory_gb <= 0
       OR p_storage_tb <= 0
       OR p_iops <= 0 THEN

        RAISE EXCEPTION
            'Current CPU, memory, storage and IOPS must be positive.';
    END IF;

    IF p_annual_growth < 0
       OR p_annual_growth > 5 THEN

        RAISE EXCEPTION
            'Annual growth must be between 0 and 5.';
    END IF;

    IF p_years < 0 OR p_years > 30 THEN

        RAISE EXCEPTION
            'Planning years must be between 0 and 30.';
    END IF;

    IF p_target_utilization <= 0
       OR p_target_utilization > 1 THEN

        RAISE EXCEPTION
            'Target utilization must be greater than 0 and at most 1.';
    END IF;

    IF p_headroom < 0 OR p_headroom > 2 THEN

        RAISE EXCEPTION
            'Headroom must be between 0 and 2.';
    END IF;

    -- --------------------------------------------------------
    -- Growth and provisioning calculations
    -- --------------------------------------------------------

    v_growth_factor :=
        POWER(1 + p_annual_growth, p_years);

    v_provisioning_factor :=
        (1 + p_headroom) / p_target_utilization;

    IF v_growth_factor > v_maximum
       OR v_provisioning_factor > v_maximum THEN

        RAISE EXCEPTION 'Calculation exceeds supported limits.';
    END IF;

    -- --------------------------------------------------------
    -- CPU
    -- --------------------------------------------------------

    resource_name := 'CPU (vCPU)';
    current_capacity := p_cpu;

    projected_demand :=
        ROUND(p_cpu * v_growth_factor, 2);

    required_capacity :=
        CEIL(p_cpu * v_growth_factor * v_provisioning_factor);

    RETURN NEXT;

    -- --------------------------------------------------------
    -- Memory
    -- --------------------------------------------------------

    resource_name := 'Memory (GB)';
    current_capacity := p_memory_gb;

    projected_demand :=
        ROUND(p_memory_gb * v_growth_factor, 2);

    required_capacity :=
        CEIL(p_memory_gb * v_growth_factor * v_provisioning_factor);

    RETURN NEXT;

    -- --------------------------------------------------------
    -- Storage
    -- --------------------------------------------------------

    resource_name := 'Storage (TB)';
    current_capacity := p_storage_tb;

    projected_demand :=
        ROUND(p_storage_tb * v_growth_factor, 2);

    required_capacity :=
        CEIL(p_storage_tb * v_growth_factor * v_provisioning_factor);

    RETURN NEXT;

    -- --------------------------------------------------------
    -- IOPS
    -- --------------------------------------------------------

    resource_name := 'IOPS';
    current_capacity := p_iops;

    projected_demand :=
        ROUND(p_iops * v_growth_factor, 2);

    required_capacity :=
        CEIL(p_iops * v_growth_factor * v_provisioning_factor);

    RETURN NEXT;

END;
$$;


-- ============================================================
-- SAMPLE CAPACITY PLANNING EXECUTION
-- ============================================================

SELECT *
FROM capacity_planning.calculate_capacity(
    16,       -- Current CPU (vCPU)
    64,       -- Current memory (GB)
    10,       -- Current storage (TB)
    12000,    -- Current IOPS
    0.25,     -- Annual growth (25%)
    3,        -- Planning horizon (years)
    0.70,     -- Target utilization (70%)
    0.20      -- Additional headroom (20%)
);


-- ============================================================
-- ALTERNATIVE: CUSTOM CAPACITY SCENARIO
-- Uncomment and execute with your own parameters.
-- ============================================================

-- SELECT *
-- FROM capacity_planning.calculate_capacity(
--     32,
--     128,
--     25,
--     25000,
--     0.30,
--     5,
--     0.65,
--     0.25
-- );


-- ============================================================
-- CAPACITY PLANNING INTERPRETATION
-- ============================================================

-- projected_demand:
-- Current capacity multiplied by compounded annual growth.
--
-- required_capacity:
-- Projected demand divided by target utilization,
-- then increased by additional operational headroom.
--
-- All required capacities are rounded upward to whole units.
--
-- Note:
-- Storage and memory units are assumed to be consistently
-- measured across the current and projected environments.
