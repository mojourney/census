"""mojo-forge's packages: prefix.dev's answer as rows, their round trip
through a batch, and the packages per day.

    pixi run test test_forge
"""

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from days import days_of
from forge import (
    ForgePackage,
    forge_batch,
    forge_query,
    forge_rows,
    forge_url,
    forge_week,
    github_repo,
    parse_forge,
    summarize_forge,
)

# prefix.dev's answer of 2026-12-26, cut to three packages: one named unlike
# its repository, one without a summary, and one made to have no attestation.
comptime ANSWER = (
    '{"data":{"channel":{"packages":{"totalCount":55,"pages":2,"page":['
    '{"name":"perno-ws","summary":"WebSocket \\"for\\" Perno","lastCreatedDate":"2026-12-22T10:00:01.248884+00:00",'
    '"latestVersion":{"version":"1.3.3"},"variants":{"page":[{"attestations":{"page":[{"certificateMetadata":'
    '{"fulcioExtensions":{"sourceRepositoryUri":"https://github.com/IbarraSamuel/perno-http"}}}]}}]}},'
    '{"name":"mist","summary":null,"lastCreatedDate":null,'
    '"latestVersion":{"version":"0.4.6"},"variants":{"page":[{"attestations":{"page":[{"certificateMetadata":null},'
    '{"certificateMetadata":{"fulcioExtensions":{"sourceRepositoryUri":"https://github.com/thatstoasty/mist"}}}]}}]}},'
    '{"name":"bare","summary":"No attestation","lastCreatedDate":"2026-12-22T10:00:01+00:00",'
    '"latestVersion":{"version":"0.1.0"},"variants":{"page":[{"attestations":{"page":[]}}]},"first":{"page":[{"createdAt":"2026-12-18T19:11:52.464851+00:00"}]}}]}}}}'
)


def test_parse() raises:
    var p = parse_forge(ANSWER, 20_000, 7)
    assert_equal(p.total, 55)
    assert_equal(p.pages, 2)
    assert_equal(len(p.packages), 3)
    assert_equal(p.packages[0].package, "perno-ws")
    assert_equal(p.packages[0].version, "1.3.3")
    assert_equal(p.packages[0].repo, "IbarraSamuel/perno-http")
    assert_equal(p.packages[0].summary, 'WebSocket "for" Perno')
    assert_equal(p.packages[0].published_at // 86_400_000_000, days_of("2026-12-22"))
    assert_equal(p.packages[1].repo, "thatstoasty/mist")
    assert_equal(p.packages[1].summary, "")
    assert_equal(p.packages[1].published_at, 0)
    assert_equal(p.packages[2].repo, "")
    assert_equal(p.packages[2].first_published // 86_400_000_000, days_of("2026-12-18"))
    assert_equal(p.packages[0].first_published, 0)


def test_parse_refuses_an_error() raises:
    with assert_raises(contains="no packages in its answer"):
        _ = parse_forge('{"data":null,"errors":[{"message":"Unknown field"}]}', 1, 1)


def test_query_and_urls() raises:
    assert_true('channel(name: \\"mojo-forge\\") { packages(limit: 50, page: 1)' in forge_query(1))
    assert_equal(forge_url("perno-ws"), "https://prefix.dev/channels/mojo-forge/packages/perno-ws")
    assert_equal(github_repo("https://github.com/a/b"), "a/b")
    assert_equal(github_repo("https://gitlab.com/a/b"), "")
    assert_equal(github_repo("https://github.com/a"), "")


def test_batch_round_trip() raises:
    var rows = forge_rows(forge_batch(parse_forge(ANSWER, 20_000, 7).packages))
    assert_equal(len(rows), 3)
    assert_equal(rows[0].as_of, 20_000)
    assert_equal(rows[0].fetched_at, 7)
    assert_equal(rows[0].repo, "IbarraSamuel/perno-http")
    assert_equal(rows[1].summary, "")
    assert_equal(rows[1].published_at, 0)
    assert_equal(rows[2].repo, "")


def _on(package: String, day: Int64) -> ForgePackage:
    return ForgePackage(package, day, 0, "1.0", "a/b", "", 0, 0)


def test_packages_per_day() raises:
    assert_equal(len(summarize_forge(List[ForgePackage]()).days), 0)
    var rows: List[ForgePackage] = [
        _on("b", 140), _on("c", 140), _on("a", 140), _on("a", 100), _on("a", 109), _on("b", 109), _on("a", 111),
    ]
    var f = summarize_forge(rows)
    assert_equal(f.days, [Int64(100), Int64(109), Int64(111), Int64(140)])
    assert_equal(f.counts, [Int64(1), Int64(2), Int64(1), Int64(3)])
    assert_equal(len(f.latest), 3)
    assert_equal(f.latest[0].package, "a")
    assert_equal(f.latest[2].package, "c")


def _published(package: String, day: Int, version: String, first: Int, last: Int) -> ForgePackage:
    comptime US = Int64(86_400_000_000)
    return ForgePackage(package, Int64(day), 0, version, "a/b", "", Int64(last) * US, Int64(first) * US)


def test_days_before_the_first_read() raises:
    """They count the first day's packages by their first upload; later rows
    and packages without a date add nothing to them."""
    var rows: List[ForgePackage] = [
        _published("a", 100, "1.0", 96, 99), _published("b", 100, "1.0", 98, 98), _published("c", 100, "1.0", 98, 98),
        _published("d", 100, "1.0", 100, 100), _on("undated", 100),
        _published("a", 101, "1.0", 96, 99), _published("late", 101, "1.0", 97, 101),
    ]
    var f = summarize_forge(rows)
    assert_equal(f.counted_from, 100)
    assert_equal(f.days, [Int64(96), Int64(97), Int64(98), Int64(99), Int64(100), Int64(101)])
    assert_equal(f.counts, [Int64(1), Int64(1), Int64(3), Int64(3), Int64(5), Int64(2)])


def test_forge_week() raises:
    # The week of days 100 to 106.
    var rows: List[ForgePackage] = [
        _published("old", 107, "1", 90, 95),
        _published("bumped", 107, "2", 90, 103),
        # Its file of day 107 is the next week's; day 106's row has this one's.
        _published("again", 106, "2", 90, 105), _published("again", 107, "3", 90, 107),
        _published("new", 107, "1", 100, 100),
        _published("later", 107, "1", 107, 107),
        # Gone by the last day.
        _published("deleted", 105, "1", 101, 101),
    ]
    var w = forge_week(rows, 100).value().copy()
    assert_equal(w.total, 4)
    assert_equal(len(w.new), 1)
    assert_equal(w.new[0].package, "new")
    assert_equal(len(w.updated), 2)
    assert_equal(w.updated[0].package, "again")
    assert_equal(w.updated[0].version, "2")
    assert_equal(w.updated[1].package, "bumped")
    # Rows that stop before the week's last day, no rows, no package yet.
    assert_true(not forge_week(rows, 102))
    assert_true(not forge_week(List[ForgePackage](), 100))
    assert_true(not forge_week(rows, 50))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
