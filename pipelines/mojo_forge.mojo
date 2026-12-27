"""Records every package of mojo-forge, the community channel for Mojo
packages on prefix.dev, each day in mojo.forge_packages: how many there are,
each one's latest version and the GitHub repository that published it. Daily
partitions from 2026-12-27, each filled at 05:30 UTC for that day
(`fire=Current`); prefix.dev only gives the packages there are now, so a
missed day can't be filled later.

The step asks prefix.dev's public GraphQL API for the channel's packages, 50
a request, and writes one row per package, `as_of` the run's day, partitioned
by month. The repository is the one the attestation of the package's latest
file names (`forge.parse_forge`), which the console links from the repo's
page. A run that doesn't get as many packages as the channel says it has
fails, so a day's rows are always its whole count.

A rerun of a day replaces that day's rows (`replace.replace_files`), with the
packages there are at the time of the rerun.

    ./build/mojo_forge run --partitions $(date -u +%F)
"""

from std.os import getenv, setenv

from morca import Cron, Ctx, Current, Daily, Day, Mapped, Pipeline, Step, morca_main
from morca.civil import now
from morca.tables import ensure_table, scan

from days import days_of, month_of
from fetch import prefix_dev
from forge import ForgePackage, forge_batch, forge_query, forge_rows, parse_forge
from lake import FORGE_PACKAGES, forge_packages_schema, forge_packages_spec
from replace import partition_files, replace_files


def _packages(as_of: Int64, fetched: Int64) raises -> List[ForgePackage]:
    """Every package of the channel, once. Raises when they aren't as many
    as the channel says, as when one is published between two pages: the
    step's retry reads them again."""
    var out = List[ForgePackage]()
    var seen = Dict[String, Bool]()
    var page = 0
    while True:
        var r = prefix_dev(forge_query(page))
        if r.status != 200:
            raise Error("prefix.dev: HTTP ", r.status)
        var got = parse_forge(r.body, as_of, fetched)
        for ref p in got.packages:
            if p.package not in seen:
                seen[p.package] = True
                out.append(p.copy())
        page += 1
        if page >= got.pages:
            if len(out) != got.total or got.total == 0:
                raise Error("prefix.dev: read ", len(out), " packages of the ", got.total, " it has")
            return out^


def refresh(mut ctx: Ctx, d: Day) raises -> Int:
    """Reads the channel's packages and replaces the day's rows in
    mojo.forge_packages. Returns the number of packages."""
    var as_of = days_of(String(d))
    var rows = _packages(as_of, now() * 1_000_000)
    var n = len(rows)
    var unnamed = 0
    for ref r in rows:
        if not r.repo:
            unnamed += 1
            ctx.log(String(r.package, ": no GitHub repository in its attestation"))

    # The month's file holds its other days too: keep their rows.
    var t = ensure_table(ctx, FORGE_PACKAGES, forge_packages_schema(), forge_packages_spec())
    var months = Dict[Int, Bool]()
    months[month_of(as_of)] = True
    var files = partition_files(t, months)
    var read_rows = Int64(0)
    if t.metadata.has_current_snapshot:
        for b in scan(ctx, t).to_batches():
            for ref r in forge_rows(b):
                if month_of(r.as_of) != month_of(as_of):
                    continue
                read_rows += 1
                if r.as_of != as_of:
                    rows.append(r.copy())
    if read_rows != files.rows:
        raise Error(
            FORGE_PACKAGES, ": read ", read_rows, " rows of the month, but its files hold ", files.rows,
        )
    var id = replace_files(ctx, t, files.paths, [forge_batch(rows)])
    ctx.log(String(
        n, " packages as of ", String(d), ", ", unnamed, " without a repository (", len(rows) - n,
        " rows of other days kept); snapshot ", id,
    ))
    return n


# replaces=: a rerun rewrites the day's rows (replace.replace_files), so
# `morca backfill --rerun` needs no --allow-append.
comptime Refresh = Step[
    "refresh",
    Day,
    Int,
    refresh,
    Mapped,
    retries=3,
    reads=[FORGE_PACKAGES],
    replaces=[FORGE_PACKAGES],
]
comptime MojoForge = Pipeline[
    "mojo_forge",
    Refresh,
    partitions=Daily["2026-12-27"],
    schedule=Cron["30 5 * * *"],  # 05:30 UTC, for that day
    fire=Current,
    catchup=False,
]


def main() raises:
    if not getenv("MORCA_WAREHOUSE"):
        _ = setenv("MORCA_WAREHOUSE", "build/warehouse")
    morca_main[MojoForge]()
