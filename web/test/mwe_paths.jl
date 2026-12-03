using Test
include(joinpath(@__DIR__, "..", "src", "mwe_paths.jl"))

@testset "Missing main checkout has no MWE output location" begin
    mktempdir() do dir
        script = joinpath(dir, "example.jl")
        # A trap fixture: finding an output must never run the script itself.
        write(script, "error(\"this fixture must not run\")")
        @test _mwe_output_path(script, nothing, "main") === nothing
        @test _mwe_output_path(script, joinpath(dir, "worktree-named-main"), "main") == joinpath(dir, "example.main.out")
        @test _mwe_output_path(script, joinpath(dir, "ordinary-name"), "worktree") == joinpath(dir, "example.worktree.out")
        @test readdir(dir) == ["example.jl"]
    end
end
