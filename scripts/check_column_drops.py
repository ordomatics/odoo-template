"""Fails when upgrading a database to this image would drop columns that hold
data. Reads only: the registry is built as for a server start, without hooks.

Odoo drops a stored field's column when the field is gone from the code but its
model is still there. Old code on a newer database therefore erases data.
A wanted removal is declared, "removed_fields": ["model.field"] in a manifest,
or ALLOW_COLUMN_DROPS="model.field ..." in the environment.

Usage: check_column_drops.py <odoo.conf> <database> [module to install ...]
Exits 3 when data would be lost, 1 when the check itself failed.
"""
import os
import sys

import odoo
from odoo import api
from odoo.modules.graph import Graph
from odoo.modules.module import get_manifest, initialize_sys_path, load_openerp_module
from odoo.modules.registry import Registry
from odoo.tools import SQL, config, sql

LOST = 3


def with_dependencies(names):
    todo, found = list(names), {}
    while todo:
        name = todo.pop()
        if name in found:
            continue
        found[name] = get_manifest(name) or {}
        todo += found[name].get("depends", [])
    return {name: manifest for name, manifest in found.items() if manifest}


def build_registry(cr, modules):
    registry = object.__new__(Registry)
    registry.init(cr.dbname)
    Registry.registries[cr.dbname] = registry
    graph = Graph()
    graph.add_module(cr, "base")
    graph.add_modules(cr, sorted(modules))
    for package in graph:
        load_openerp_module(package.name)
        registry.load(cr, package)
    registry.setup_models(cr)
    return registry, {package.name for package in graph}


def dropped_columns(cr, registry, loaded, renamed):
    """(model, field) of the stored base fields an upgrade would unlink: no
    longer in the code, and known only to modules that are."""
    cr.execute("""
        SELECT f.model, f.name, array_agg(d.module)
          FROM ir_model_fields f
          JOIN ir_model_data d ON d.model = 'ir.model.fields' AND d.res_id = f.id
         WHERE f.state = 'base' AND f.store AND f.related IS NULL
               AND NOT coalesce(d.noupdate, false)
      GROUP BY f.id, f.model, f.name""")
    for model_name, name, modules in cr.fetchall():
        model = registry.get(model_name)
        if model is None or name in model._fields or name in odoo.models.MAGIC_COLUMNS:
            continue
        # A module this image lacks is not upgraded, so it keeps its fields.
        if not {renamed.get(module, module) for module in modules} <= loaded:
            continue
        if sql.table_kind(cr, model._table) == sql.TableKind.Regular \
                and sql.column_exists(cr, model._table, name):
            yield model_name, name, model._table


def main(conf, db_name, to_init):
    config.parse_config(["--config", conf, "--database", db_name, "--no-http",
                         "--log-level=error"])
    initialize_sys_path()
    with odoo.sql_db.db_connect(db_name).cursor() as cr:
        cr.execute("SET TRANSACTION READ ONLY")
        cr.execute("SELECT name FROM ir_module_module"
                   " WHERE state IN ('installed', 'to upgrade')")
        installed = {name for (name,) in cr.fetchall()}
        available = {name: get_manifest(name) for name in odoo.modules.get_modules()}
        renamed = {old: new for new, manifest in available.items()
                   for old in manifest.get("renamed_from") or [] if old in installed}
        wanted = {renamed.get(name, name) for name in installed} | set(to_init)
        modules = with_dependencies(wanted)
        allowed = set(os.environ.get("ALLOW_COLUMN_DROPS", "").split())
        for manifest in modules.values():
            allowed |= set(manifest.get("removed_fields") or [])

        registry, loaded = build_registry(cr, modules)
        lost = []
        for model, name, table in dropped_columns(cr, registry, loaded, renamed):
            if f"{model}.{name}" in allowed:
                continue
            cr.execute(SQL(
                "SELECT count(*) FROM %s WHERE %s::text !~ '^(false|0([.]0+)?|[[:space:]]*)$'",
                SQL.identifier(table), SQL.identifier(name)))
            [rows] = cr.fetchone()
            if rows:
                lost.append((model, name, rows))
        cr.rollback()

    if not lost:
        print(f"✅ No column with data would be dropped in {db_name}")
        return 0
    print(f"❌ {db_name}: this image does not know {len(lost)} field(s) that hold data; "
          "upgrading would erase them:")
    for model, name, rows in sorted(lost):
        print(f"   {model}.{name} ({rows} rows)")
    print("   Older code than the database's? Fix the module's version. Removed on "
          'purpose? Declare "removed_fields" in a manifest.')
    return LOST


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
