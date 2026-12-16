CREATE TABLE [dbo].[Course]
(
    [CourseId]   INT            NOT NULL,
    [CourseName] NVARCHAR (100) NOT NULL,
    CONSTRAINT [PK_Course] PRIMARY KEY CLUSTERED ([CourseId] ASC)
);
