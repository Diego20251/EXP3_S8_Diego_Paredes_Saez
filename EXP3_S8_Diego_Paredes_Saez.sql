----------------------------------------------------------------
-- Caso 1
----------------------------------------------------------------
----------------------------------------------------------------
-- Trigger: Actualización automática de TOTAL_CONSUMOS
----------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_consumo_total
AFTER INSERT OR UPDATE OR DELETE ON consumo
FOR EACH ROW
BEGIN
    -- Caso: Inserción de un nuevo consumo
    IF INSERTING THEN
        UPDATE total_consumos
        SET monto_consumos = NVL(monto_consumos,0) + :NEW.monto
        WHERE id_huesped = :NEW.id_huesped;

    -- Caso: Actualización de un consumo existente
    ELSIF UPDATING THEN
        UPDATE total_consumos
        SET monto_consumos = NVL(monto_consumos,0) - :OLD.monto + :NEW.monto
        WHERE id_huesped = :NEW.id_huesped;

    -- Caso: Eliminación de un consumo
    ELSIF DELETING THEN
        UPDATE total_consumos
        SET monto_consumos = NVL(monto_consumos,0) - :OLD.monto
        WHERE id_huesped = :OLD.id_huesped;
    END IF;
END;
/

---

----------------------------------------------------------------
-- Bloque anónimo de pruebas
---------------------------------------------------------------- 

DECLARE
BEGIN
    -- 1. Insertar un nuevo consumo (para huésped 340006, reserva 1587, monto 150)
    INSERT INTO consumo (id_consumo, id_reserva, id_huesped, monto)
    VALUES ( (SELECT MAX(id_consumo)+1 FROM consumo), 1587, 340006, 150 );

    -- 2. Eliminar el consumo con ID 11473
    DELETE FROM consumo
    WHERE id_consumo = 11473;

    -- 3. Actualizar a US$95 el consumo con ID 10688
    UPDATE consumo
    SET monto = 95
    WHERE id_consumo = 10688;

    COMMIT;
END;
/
```

----------------------------------------------------------------
-- Verificación
----------------------------------------------------------------
----------------------------------------------------------------
-- Revisar consumos afectados
----------------------------------------------------------------

SELECT * FROM consumo
WHERE id_huesped = 340006 OR id_consumo IN (11473,10688);

----------------------------------------------------------------
-- Revisar totales actualizados
---------------------------------------------------------------- 
SELECT * FROM total_consumos
WHERE id_huesped = 340006;

----------------------------------------------------------------
-- Caso 2
----------------------------------------------------------------
----------------------------------------------------------------
-- Diseño del Package PKG_COBRANZA
----------------------------------------------------------------

CREATE OR REPLACE PACKAGE BODY pkg_cobranza AS

    FUNCTION fn_monto_tours(p_id_huesped NUMBER) RETURN NUMBER IS
        v_total NUMBER := 0;
    BEGIN
        SELECT NVL(SUM(t.valor_tour * ht.num_personas),0)
        INTO v_total
        FROM huesped_tour ht
        JOIN tour t ON ht.id_tour = t.id_tour
        WHERE ht.id_huesped = p_id_huesped;

        RETURN v_total;
    EXCEPTION
        WHEN OTHERS THEN
            EXECUTE IMMEDIATE
                'INSERT INTO REG_ERRORES (ID_ERROR, NOMSUBPROGRAMA, MSG_ERROR)
                 VALUES (:1, :2, :3)'
            USING SQ_ERROR.NEXTVAL, 'FN_MONTO_TOURS', SQLERRM;
            RETURN 0;
    END;

    FUNCTION fn_monto_consumos(p_id_huesped NUMBER) RETURN NUMBER IS
        v_total NUMBER := 0;
    BEGIN
        SELECT NVL(monto_consumos,0)
        INTO v_total
        FROM total_consumos
        WHERE id_huesped = p_id_huesped;

        RETURN v_total;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RETURN 0;
        WHEN OTHERS THEN
            EXECUTE IMMEDIATE
                'INSERT INTO REG_ERRORES (ID_ERROR, NOMSUBPROGRAMA, MSG_ERROR)
                 VALUES (:1, :2, :3)'
            USING SQ_ERROR.NEXTVAL, 'FN_MONTO_CONSUMOS', SQLERRM;
            RETURN 0;
    END;

    FUNCTION fn_agencia_huesped(p_id_huesped NUMBER) RETURN VARCHAR2 IS
        v_agencia VARCHAR2(40);
    BEGIN
        SELECT a.nom_agencia
        INTO v_agencia
        FROM huesped h
        JOIN agencia a ON h.id_agencia = a.id_agencia
        WHERE h.id_huesped = p_id_huesped;

        RETURN v_agencia;
    EXCEPTION
        WHEN OTHERS THEN
            EXECUTE IMMEDIATE
                'INSERT INTO REG_ERRORES (ID_ERROR, NOMSUBPROGRAMA, MSG_ERROR)
                 VALUES (:1, :2, :3)'
            USING SQ_ERROR.NEXTVAL, 'FN_AGENCIA_HUESPED', SQLERRM;
            RETURN 'NO REGISTRA AGENCIA';
    END;

    PROCEDURE pr_calcular_pagos(p_fecha_salida DATE, p_valor_dolar NUMBER) IS
    BEGIN
        EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_DIARIO_HUESPEDES';
        EXECUTE IMMEDIATE 'TRUNCATE TABLE REG_ERRORES';

        FOR r IN (
            SELECT h.id_huesped        AS huesped_id,
                   h.nom_huesped || ' ' || h.appat_huesped || ' ' || h.apmat_huesped AS nombre,
                   r.id_reserva        AS reserva_id,
                   r.estadia           AS dias_estadia,
                   hab.valor_habitacion AS valor_hab,
                   hab.valor_minibar    AS valor_minibar,
                   h.id_agencia         AS agencia_id
            FROM reserva r
            JOIN huesped h ON r.id_huesped = h.id_huesped
            JOIN detalle_reserva dr ON r.id_reserva = dr.id_reserva
            JOIN habitacion hab ON dr.id_habitacion = hab.id_habitacion
            WHERE r.ingreso + r.estadia = p_fecha_salida
        ) LOOP
            DECLARE
                v_consumos NUMBER := 0;
                v_tours NUMBER := 0;
                v_subtotal NUMBER := 0;
                v_desc_agencia NUMBER := 0;
                v_total NUMBER := 0;
                v_agencia VARCHAR2(40);
                v_alojamiento NUMBER := 0;
            BEGIN
                v_consumos := fn_monto_consumos(r.huesped_id);
                v_tours := fn_monto_tours(r.huesped_id);
                v_agencia := fn_agencia_huesped(r.huesped_id);

                v_alojamiento := (r.valor_hab + r.valor_minibar) * r.dias_estadia;

                v_subtotal := v_alojamiento + v_consumos + v_tours
                              + (35000/p_valor_dolar); -- valor por persona en USD

                IF v_agencia = 'Viajes Alberti' THEN
                    v_desc_agencia := ROUND(v_subtotal * 0.12);
                END IF;

                v_total := v_subtotal - v_desc_agencia;

                INSERT INTO DETALLE_DIARIO_HUESPEDES (
                    ID_HUESPED, NOMBRE, AGENCIA,
                    ALOJAMIENTO, CONSUMOS, TOURS,
                    SUBTOTAL_PAGO, DESCUENTOS_AGENCIA, TOTAL
                ) VALUES (
                    r.huesped_id, r.nombre, v_agencia,
                    ROUND(v_alojamiento), ROUND(v_consumos), ROUND(v_tours),
                    ROUND(v_subtotal), ROUND(v_desc_agencia), ROUND(v_total)
                );
            EXCEPTION
                WHEN OTHERS THEN
                    EXECUTE IMMEDIATE
                        'INSERT INTO REG_ERRORES (ID_ERROR, NOMSUBPROGRAMA, MSG_ERROR)
                         VALUES (:1, :2, :3)'
                    USING SQ_ERROR.NEXTVAL, 'PR_CALCULAR_PAGOS', SQLERRM;
            END;
        END LOOP;
        COMMIT;
    END;

END pkg_cobranza;
/
----------------------------------------------------------------
-- Ejecución
----------------------------------------------------------------

BEGIN
    pkg_cobranza.pr_calcular_pagos(
        p_fecha_salida => TO_DATE('18/08/2021','DD/MM/YYYY'),
        p_valor_dolar  => 915
    );
END;
/
----------------------------------------------------------------
-- Verificar resultados
---------------------------------------------------------------- 
SELECT * FROM detalle_diario_huespedes;
SELECT * FROM reg_errores;