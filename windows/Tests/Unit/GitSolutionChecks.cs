using MarGibFiles.Editing;
using MarGibFiles.Git;

namespace MarGibFiles.Tests;

/// <summary>The result of a conflict while it is written.</summary>
internal static class GitSolutionChecks
{
    private static GitSolution Make(params GitPiece[] pieces) => new(pieces);
    private static readonly GitPiece First = new("m1\nm2\n", "b\n", "o1\n"), Gone = new("", "x\n", "y\n");
    private static string Decisions(GitSolution s) { s.Look(); return string.Join(" ", s.Spots.Select(p => p.Decision)); }
    private static string Places(GitSolution s) => string.Join(" ", s.Spots.Select(p => $"{p.From}-{p.To}"));

    public static void SidesHaveTheSameHeight()
    {
        var s = Make(new GitPiece("a\n"), First, new GitPiece("z\n"), Gone, new GitPiece("end"));
        Check.Same("a m1 m2 z  end", string.Join(" ", s.Mine.Select(l => l.Text)));
        Check.Same("a o1  z y end", string.Join(" ", s.Other.Select(l => l.Text)));
        Check.Same("1 2 3 4  5", string.Join(" ", s.Mine.Select(l => l.Old?.ToString())));
        Check.Same("1 2  3 4 5", string.Join(" ", s.Other.Select(l => l.New?.ToString())));
        Check.Same("a\nm1\nm2\no1\nz\ny\nend", s.Text);
        Check.Same("1-4 5-6", Places(s));
        Check.True(!s.IsDone, "nothing was decided yet");
    }

    public static void DecisionsAreReadFromTheText()
    {
        var s = Make(new GitPiece("a\n"), First, new GitPiece("z\n"), Gone, new GitPiece("end"));
        s.Decide(new[] { s.Spots[0] }, GitDecision.Mine);
        Check.Same("a\nm1\nm2\nz\ny\nend", s.Text);
        Check.Same("1-3 4-5", Places(s));
        Check.Same("Mine None", Decisions(s));
        s.Decide(s.Spots, GitDecision.Other);
        Check.Same("a\no1\nz\ny\nend", s.Text);
        s.Decide(s.Spots, GitDecision.Mine);
        Check.Same("a\nm1\nm2\nz\nend", s.Text);
        Check.Same("1-3 4-4", Places(s));
        Check.True(s.IsDone, "all is decided");
        // One step takes back what one button has done
        s.Document.Undo();
        Check.Same("a\no1\nz\ny\nend", s.Text);
        Check.Same("1-2 3-4", Places(s));
        Check.Same("Other Other", Decisions(s));
        s.Document.Undo();
        s.Document.Undo();
        Check.Same("1-4 5-6", Places(s));
        Check.Same("None None", Decisions(s));
        s.Decide(s.Spots, GitDecision.Both);
        Check.Same("Both Both", Decisions(s));
    }

    public static void WhatIsWrittenMovesThePlaces()
    {
        var s = Make(new GitPiece("a\n"), First, new GitPiece("z\n"), Gone, new GitPiece("end"));
        var d = s.Document;
        // Above and between them
        d.Replace(new Place(0, 1), new Place(0, 1), "\nnew");
        d.Replace(new Place(5, 0), new Place(5, 0), "q\n");
        Check.Same("2-5 7-8", Places(s));
        Check.Same("None None", Decisions(s));
        // In one of them
        d.Replace(new Place(4, 2), new Place(4, 2), "!\nmore");
        Check.Same("2-6 8-9", Places(s));
        Check.Same("Own None", Decisions(s));
        d.Undo();
        Check.Same("None None", Decisions(s));
        // Its lines are deleted, as they are marked with the mouse
        d.Replace(new Place(2, 0), new Place(5, 0), "");
        Check.Same("2-2 4-5", Places(s));
        d.Undo();
        Check.Same("2-5 7-8", Places(s));
        // From the line above into it
        d.Replace(new Place(1, 1), new Place(3, 1), "");
        Check.Same("Own None", Decisions(s));
        d.Undo();
        Check.Same("a\nnew\nm1\nm2\no1\nq\nz\ny\nend", s.Text);
        Check.Same("7-8", Places(s).Split(' ')[1]);
        s.Decide(new[] { s.Spots[1] }, GitDecision.Mine);
        Check.Same("a\nnew\nm1\nm2\no1\nq\nz\nend", s.Text);
    }

    /// <summary>The last line of the file may have no end, on one side or on both.</summary>
    public static void TheEndOfTheFile()
    {
        var s = Make(new GitPiece("a\n"), new GitPiece("m", "b", "o\n"));
        Check.Same("a\nm\no\n", s.Text);
        s.Decide(s.Spots, GitDecision.Mine);
        Check.Same("a\nm", s.Text);
        Check.Same("Mine", Decisions(s));
        s.Decide(s.Spots, GitDecision.Other);
        Check.Same("a\no\n", s.Text);
        s.Document.Undo();
        s.Document.Undo();
        Check.Same("None", Decisions(s));
        s = Make(new GitPiece("m\n", "", ""));
        s.Decide(s.Spots, GitDecision.Other);
        Check.Same("", s.Text);
        Check.Same("Other", Decisions(s));
        s.Decide(s.Spots, GitDecision.Mine);
        Check.Same("m\n", s.Text);
        // Solved in another program
        Check.True(Make(new GitPiece("done\n")).IsDone, "there is nothing to decide");
    }

    /// <summary>Whatever is written, the places stay inside the text and undoing brings them back.</summary>
    public static void AnyWriting()
    {
        var random = new Random(7);
        for (int round = 0; round < 300; round++)
        {
            var s = Make(new GitPiece("a\nb\n"), First, new GitPiece("z\nz\n"), Gone, new GitPiece("p\n"), new GitPiece("k", "", "l\nl\n"));
            string whole = s.Text;
            int steps = 0;
            for (int i = 0; i < 12; i++)
            {
                if (random.Next(3) == 0) s.Decide(new[] { s.Spots[random.Next(3)] }, (GitDecision)random.Next(1, 4));
                else
                {
                    int line = random.Next(s.Document.Count), to = Math.Min(s.Document.Count - 1, line + random.Next(3));
                    Place from = new(line, random.Next(s.Document[line].Length + 1)), end = new(to, s.Document[to].Length);
                    s.Document.Replace(from, end, new[] { "", "x", "\n", "x\ny\n" }[random.Next(4)]);
                }
                steps++;
                int before = 0;
                foreach (var spot in s.Spots)
                {
                    Check.True(spot.From >= 0 && spot.From <= spot.To && spot.To <= s.Document.Count, $"round {round}: {Places(s)} of {s.Document.Count}");
                    before = spot.To;
                }
                s.Look();
            }
            while (s.Document.Undo()) { }
            Check.Same(whole, s.Text);
            Check.Same("2-5 7-8 9-13", Places(s));
            Check.True(s.Spots.All(p => p.Decision != GitDecision.Own), Decisions(s));
        }
    }
}
