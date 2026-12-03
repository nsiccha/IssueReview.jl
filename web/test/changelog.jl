using Test
using TOML

@testset "Changelog matches the public API version" begin
    root = dirname(@__DIR__)
    version = VersionNumber(TOML.parsefile(joinpath(root, "Project.toml"))["version"])
    matches = (match(r"^## (\d+\.\d+\.\d+)\s*$", line)
        for line in eachline(joinpath(root, "CHANGELOG.md")))
    headings = [VersionNumber(m[1]) for m in matches if m !== nothing]
    @test !isempty(headings)
    @test first(headings) == version
    @test allunique(headings)
    @test issorted(headings; rev=true)
end
