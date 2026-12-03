-- Vistas maestras para la aplicación (PROPUESTA, pendiente de aprobación).
-- Solo lectura. Nombres de columna de ACRD: CONFIRMAR en la versión instalada.

-- VW_EJECUTIVOS_COMERCIALES_APP
SELECT V."SlpCode", V."SlpName", V."Active"
FROM "OSLP" V;

-- VW_CLIENTES_APP
SELECT C."CardCode", C."CardName", C."SlpCode", C."frozenFor" AS "Inactivo",
       C."UpdateDate"
FROM "OCRD" C
WHERE C."CardType" = 'C';

-- VW_HISTORIAL_EJECUTIVO_CLIENTE_APP
-- ACRD guarda una fila por cada versión del socio de negocio. Solo interesan
-- las versiones donde cambió el SlpCode; ese filtro se hace en Laravel al
-- construir commercial_assignments_history.
SELECT H."CardCode", H."LogInstanc", H."SlpCode", H."UpdateDate"
FROM "ACRD" H
INNER JOIN "OCRD" C ON C."CardCode" = H."CardCode"
                   AND C."CardType" = 'C';
