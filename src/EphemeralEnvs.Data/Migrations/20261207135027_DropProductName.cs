using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace EphemeralEnvs.Data.Migrations
{
    /// <summary>
    /// Contract step of the rename products.name -> title (docs/migrations.md). The safety is that PostgreSQL runs a
    /// migration as ONE transaction: if `title` cannot become required because a row still has none, the whole migration is
    /// rolled back and the column is not dropped (ContractMigrationTests; the order of the two operations does not change
    /// that). EF scaffolded `defaultValue: ""` for the required column, which would fill such rows with empty strings
    /// silently: it was removed by hand. The DropColumn, which EF cannot scaffold (its snapshot lost the column in the
    /// release before), was added by hand.
    /// </summary>
    [ContractMigration("name is neither read nor written since the previous release, whose rows all have a title; "
        + "if one does not, NOT NULL on title fails and the whole migration, the drop included, is rolled back")]
    public partial class DropProductName : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AlterColumn<string>(
                name: "title",
                table: "products",
                type: "character varying(200)",
                maxLength: 200,
                nullable: false,
                oldClrType: typeof(string),
                oldType: "character varying(200)",
                oldMaxLength: 200,
                oldNullable: true);

            migrationBuilder.DropColumn(
                name: "name",
                table: "products");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "name",
                table: "products",
                type: "character varying(200)",
                maxLength: 200,
                nullable: true);

            migrationBuilder.Sql("UPDATE products SET name = title");

            migrationBuilder.AlterColumn<string>(
                name: "title",
                table: "products",
                type: "character varying(200)",
                maxLength: 200,
                nullable: true,
                oldClrType: typeof(string),
                oldType: "character varying(200)",
                oldMaxLength: 200);
        }
    }
}
