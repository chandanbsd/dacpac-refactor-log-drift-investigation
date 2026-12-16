CREATE TABLE [school].[Student]
(
    [StudentId] INT           NOT NULL IDENTITY (1, 1),
    [FirstName] NVARCHAR (50) NOT NULL,
    [LastName]  NVARCHAR (50) NOT NULL,
    CONSTRAINT [PK_Student] PRIMARY KEY CLUSTERED ([StudentId] ASC)
);
